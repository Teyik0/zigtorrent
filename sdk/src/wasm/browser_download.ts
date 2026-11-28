import type { Result, SdkError } from "../result";
import { capture, capture_async } from "../result";
import type { TorrentMetadata } from "../types";
import { BrowserCore } from "./browser_abi";
import { type BrowserOptions, browser_options } from "./browser_options";
import { BrowserQueue } from "./browser_queue";
import type {
    BrowserDownload,
    BrowserDownloadOptions,
    BrowserDownloadSnapshot,
} from "./browser_types";

const output_high_bytes = 262_144;
const output_low_bytes = 65_536;
const turns_max = 64;

export class BrowserDriver {
    readonly completion: Promise<Result<BrowserDownloadSnapshot>>;
    private readonly metadata_ready: Promise<Result<TorrentMetadata>>;
    private resolve_completion!: (result: Result<BrowserDownloadSnapshot>) => void;
    private resolve_metadata!: (result: Result<TorrentMetadata>) => void;
    private prepare_metadata: ((metadata: TorrentMetadata) => Promise<void>) | undefined;
    private readonly queue = new BrowserQueue();
    private core: BrowserCore | undefined;
    private phase: BrowserDownloadSnapshot["phase"] = "transferring";
    private failure: SdkError | null = null;
    private settled: boolean;
    private pumping: boolean;
    private pending = 0;
    private timer: ReturnType<typeof setInterval> | undefined;
    private scheduled: ReturnType<typeof setTimeout> | undefined;
    private readonly options: BrowserOptions;

    constructor(options: BrowserOptions) {
        this.options = options;
        this.settled = false;
        this.pumping = false;
        this.completion = new Promise((resolve) => {
            this.resolve_completion = resolve;
        });
        this.metadata_ready = new Promise((resolve) => {
            this.resolve_metadata = resolve;
        });
        const { channel } = options;
        channel.binaryType = "arraybuffer";
        channel.bufferedAmountLowThreshold = output_low_bytes;
        channel.addEventListener("message", this.message);
        channel.addEventListener("open", this.wake);
        channel.addEventListener("bufferedamountlow", this.wake);
        channel.addEventListener("error", this.transport_error);
        channel.addEventListener("close", this.transport_close);
        options.signal?.addEventListener("abort", this.aborted, { once: true });
        if (options.signal?.aborted) {
            this.aborted();
        }
    }

    private readonly aborted = (): void => {
        this.close();
    };

    private readonly message = (event: MessageEvent<unknown>): void => {
        try {
            if (!this.settled) {
                this.queue.push(event.data);
            }
            this.launch();
        } catch (cause) {
            this.fail(cause);
        }
    };
    private readonly wake = (): void => {
        this.launch();
    };
    private readonly transport_error = (): void => {
        this.fail(new Error("NativeFailure"));
    };
    private readonly transport_close = (): void => {
        const { core } = this;
        if (!core) {
            this.fail(new Error("EndOfStream"));
            return;
        }
        try {
            core.check(core.exports.zt_browser_end_input(core.now()));
            if (this.pending === 1) {
                this.pending = 0;
            }
            this.launch();
        } catch (cause) {
            this.fail(cause);
        }
    };

    private start(core: BrowserCore): void {
        this.core = core;
        if (this.settled) {
            core.exports.zt_browser_cancel();
            throw this.failure ?? new Error("EndOfStream");
        }
        this.timer = setInterval(
            () => {
                try {
                    core.check(core.exports.zt_browser_tick(core.now()));
                    this.launch();
                } catch (cause) {
                    this.fail(cause);
                }
            },
            Math.min(this.options.timeout_ms, 50)
        );
    }

    initialize(core: BrowserCore, metadata = core.metadata()): BrowserDownload {
        this.start(core);
        this.resolve_metadata({ data: metadata, error: null });
        this.launch();
        return this.public_handle(metadata);
    }

    initialize_magnet(
        core: BrowserCore,
        prepare: (metadata: TorrentMetadata) => Promise<void>
    ): Promise<Result<BrowserDownload>> {
        this.prepare_metadata = prepare;
        this.phase = "metadata";
        this.start(core);
        this.launch();
        return this.metadata_ready.then((result) =>
            result.error ? result : { data: this.public_handle(result.data), error: null }
        );
    }

    private public_handle(metadata: TorrentMetadata): BrowserDownload {
        return Object.freeze({
            close: () => Promise.resolve(capture(() => this.close())),
            completion: this.completion,
            metadata,
            snapshot: () => capture(() => this.snapshot()),
        });
    }

    private snapshot(): BrowserDownloadSnapshot {
        const exports = this.core?.exports;
        return Object.freeze({
            error: this.failure,
            phase: this.phase,
            piece_count: exports?.zt_browser_piece_count() ?? 0,
            received_bytes: exports?.zt_browser_received_bytes() ?? 0n,
            resumed_bytes: exports?.zt_browser_resumed_bytes() ?? 0n,
            total_bytes: exports?.zt_browser_total_bytes() ?? 0n,
            tracker_error: null,
            verified_bytes: exports?.zt_browser_verified_bytes() ?? 0n,
            written_bytes: exports?.zt_browser_written_bytes() ?? 0n,
        });
    }

    private cleanup(): void {
        clearInterval(this.timer);
        clearTimeout(this.scheduled);
        this.options.signal?.removeEventListener("abort", this.aborted);
        this.queue.clear();
        const { channel } = this.options;
        channel.removeEventListener("message", this.message);
        channel.removeEventListener("open", this.wake);
        channel.removeEventListener("bufferedamountlow", this.wake);
        channel.removeEventListener("error", this.transport_error);
        channel.removeEventListener("close", this.transport_close);
        channel.close();
    }

    fail(cause: unknown): void {
        if (this.settled) {
            return;
        }
        const result = capture<BrowserDownloadSnapshot>(() => {
            throw cause;
        });
        this.failure = Object.freeze(result.error);
        if (this.phase !== "closed") {
            this.phase = "failed";
        }
        this.settled = true;
        this.core?.exports.zt_browser_cancel();
        if (this.pending === 1) {
            this.core?.exports.zt_browser_ack_output(0, this.core.now());
        }
        this.resolve_completion(result);
        if (result.error) {
            this.resolve_metadata({ data: null, error: result.error });
        }
        this.cleanup();
    }

    private close(): void {
        if (!this.settled) {
            this.phase = "closed";
            this.fail(new Error("Canceled"));
        }
    }

    private finish(): void {
        this.phase = "complete";
        this.settled = true;
        this.resolve_completion({ data: this.snapshot(), error: null });
        this.cleanup();
    }

    private send(core: BrowserCore): boolean {
        const { channel } = this.options;
        this.pending = 1;
        if (channel.readyState !== "open" || channel.bufferedAmount >= output_high_bytes) {
            return false;
        }
        const { exports } = core;
        channel.send(core.view(exports.zt_browser_output_ptr(), exports.zt_browser_output_len()));
        core.check(exports.zt_browser_ack_output(1, core.now()));
        this.pending = 0;
        return true;
    }

    private async store(core: BrowserCore, action: number): Promise<void> {
        const { exports } = core;
        this.pending = action;
        this.phase = action === 2 ? "storing" : "flushing";
        let success = false;
        try {
            if (action === 2) {
                await this.options.storage.write(
                    exports.zt_browser_piece_offset(),
                    core.view(exports.zt_browser_piece_ptr(), exports.zt_browser_piece_len())
                );
            } else {
                await this.options.storage.flush();
            }
            success = true;
        } catch (cause) {
            this.fail(cause);
        }
        const ack = action === 2 ? exports.zt_browser_ack_store : exports.zt_browser_ack_flush;
        const status = ack(success ? 1 : 0, core.now());
        this.pending = 0;
        if (!this.settled) {
            core.check(status);
        }
    }

    private async resume(core: BrowserCore): Promise<void> {
        const { exports } = core;
        this.pending = 7;
        this.phase = "checking";
        let present = false;
        try {
            const { read_existing } = this.options.storage;
            if (!read_existing) {
                throw new Error("ResumeStorageRequired");
            }
            const result = await read_existing(
                exports.zt_browser_resume_offset(),
                core.view(exports.zt_browser_resume_ptr(), exports.zt_browser_resume_len())
            );
            if (typeof result !== "boolean") {
                throw new TypeError("InvalidResumeRead");
            }
            present = result;
        } catch (cause) {
            this.fail(cause);
        }
        const status = exports.zt_browser_ack_resume(present ? 1 : 0, core.now());
        this.pending = 0;
        if (!this.settled) {
            core.check(status);
        }
    }

    private async prepare(core: BrowserCore): Promise<void> {
        this.pending = 6;
        this.phase = "metadata";
        let metadata: TorrentMetadata | undefined;
        let accepted = false;
        try {
            metadata = core.metadata();
            if (!this.prepare_metadata) {
                throw new Error("StorageNotReady");
            }
            await this.prepare_metadata(metadata);
            accepted = !this.settled;
        } catch (cause) {
            this.fail(cause);
        }
        const status = core.exports.zt_browser_ack_metadata(accepted ? 1 : 0, core.now());
        this.pending = 0;
        if (!this.settled) {
            core.check(status);
            if (metadata) {
                this.resolve_metadata({ data: metadata, error: null });
            }
        }
    }

    private feed(core: BrowserCore): boolean {
        const { exports } = core;
        const chunk = this.queue.peek(exports.zt_browser_input_capacity());
        if (!chunk) {
            return false;
        }
        core.view(exports.zt_browser_input_ptr(), chunk.byteLength).set(chunk);
        const status = exports.zt_browser_feed(chunk.byteLength, core.now());
        const consumed = exports.zt_browser_consumed();
        if (consumed > 0) {
            this.queue.consume(consumed);
        }
        core.check(status);
        if (consumed === 0 && exports.zt_browser_action() === 0) {
            throw new Error("InvalidEngineRequest");
        }
        return true;
    }

    private schedule(): void {
        if (this.settled || this.scheduled !== undefined) {
            return;
        }
        this.scheduled = setTimeout(() => {
            this.scheduled = undefined;
            this.launch();
        }, 0);
    }

    private launch(): void {
        try {
            this.pump();
        } catch (cause) {
            this.fail(cause);
        }
    }

    private begin_async(operation: Promise<void>): void {
        operation.then(
            () => {
                this.pumping = false;
                this.launch();
            },
            (cause: unknown) => {
                this.pumping = false;
                this.fail(cause);
            }
        );
    }

    private step(core: BrowserCore): boolean {
        const action = core.exports.zt_browser_action();
        if (action === 0) {
            this.phase = core.exports.zt_browser_source_len() === 0 ? "metadata" : "transferring";
            return this.feed(core);
        }
        if (action === 1) {
            return this.send(core);
        }
        if (action === 2 || action === 3) {
            this.begin_async(this.store(core, action));
            return false;
        }
        if (action === 7) {
            this.begin_async(this.resume(core));
            return false;
        }
        if (action === 6) {
            this.begin_async(this.prepare(core));
            return false;
        }
        if (action === 4) {
            this.finish();
            return false;
        }
        if (action === 5) {
            throw core.error();
        }
        throw new Error("InvalidEngineRequest");
    }

    private pump(): void {
        const { core } = this;
        if (!core || this.pumping || this.settled) {
            return;
        }
        this.pumping = true;
        let reschedule = false;
        try {
            for (let turns = 0; turns < turns_max && !this.settled; turns += 1) {
                if (!this.step(core)) {
                    return;
                }
            }
            reschedule = true;
        } catch (cause) {
            this.fail(cause);
        } finally {
            if (
                this.pending !== 2 &&
                this.pending !== 3 &&
                this.pending !== 6 &&
                this.pending !== 7
            ) {
                this.pumping = false;
            }
            if (reschedule) {
                this.schedule();
            }
        }
    }
}

export function create_wasm_download(
    binary: BufferSource,
    options: BrowserDownloadOptions
): Promise<Result<BrowserDownload>> {
    return capture_async(async () => {
        const captured = browser_options(options);
        const driver = new BrowserDriver(captured);
        try {
            const core = await BrowserCore.create(
                binary,
                captured.torrent,
                captured.peer_id,
                captured.timeout_ms,
                captured.resume_existing
            );
            return driver.initialize(core);
        } catch (cause) {
            driver.fail(cause);
            throw cause;
        }
    });
}
