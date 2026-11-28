import type { Result, SdkError } from "../result";
import { capture } from "../result";
import { BrowserQueue } from "./browser_queue";
import type { BrowserSeedCore } from "./browser_seed_abi";
import type { BrowserSeedSnapshot, BrowserSeedStorage } from "./browser_seed_types";

const close_reasons = ["none", "peer_closed", "canceled"] as const;
const sctp_user_abort_code = 12;

type DriverOptions = Readonly<{
    storage: BrowserSeedStorage;
    timeout_ms: number;
    signal?: AbortSignal;
}>;

export class BrowserSeedDriver {
    readonly ready: Promise<Result<void>>;
    readonly completion: Promise<Result<BrowserSeedSnapshot>>;
    private resolve_ready!: (result: Result<void>) => void;
    private resolve_completion!: (result: Result<BrowserSeedSnapshot>) => void;
    private readonly core: BrowserSeedCore;
    private readonly options: DriverOptions;
    private readonly queue = new BrowserQueue();
    private channel: RTCDataChannel | undefined;
    private phase: BrowserSeedSnapshot["phase"] = "verifying";
    private failure: SdkError | null = null;
    private settled: boolean;
    private pumping: boolean;
    private pending = 0;
    private readonly timer: ReturnType<typeof setInterval>;
    private scheduled: ReturnType<typeof setTimeout> | undefined;

    constructor(core: BrowserSeedCore, options: DriverOptions) {
        this.core = core;
        this.options = options;
        this.settled = false;
        this.pumping = false;
        this.ready = new Promise((resolve) => {
            this.resolve_ready = resolve;
        });
        this.completion = new Promise((resolve) => {
            this.resolve_completion = resolve;
        });
        this.timer = setInterval(this.tick, Math.min(options.timeout_ms, 50));
        options.signal?.addEventListener("abort", this.abort, { once: true });
        if (options.signal?.aborted) {
            this.abort();
        }
    }

    start(): void {
        this.launch();
    }

    attach(channel: RTCDataChannel): void {
        if (this.channel || this.settled) {
            channel.close();
            throw new Error("UnexpectedDataChannel");
        }
        if (
            !(channel instanceof RTCDataChannel && channel.ordered) ||
            channel.maxRetransmits !== null ||
            channel.maxPacketLifeTime !== null
        ) {
            throw new Error("ReliableOrderedChannelRequired");
        }
        this.channel = channel;
        channel.binaryType = "arraybuffer";
        channel.bufferedAmountLowThreshold = 65_536;
        channel.addEventListener("message", this.message);
        channel.addEventListener("open", this.wake);
        channel.addEventListener("bufferedamountlow", this.wake);
        channel.addEventListener("error", this.channel_error);
        channel.addEventListener("close", this.channel_closed);
        this.core.check(this.core.exports.zt_seed_begin_peer(this.core.now()));
        this.phase = "seeding";
        this.launch();
    }

    snapshot(): BrowserSeedSnapshot {
        const { exports } = this.core;
        const reason = exports.zt_seed_close_reason();
        const close_reason = close_reasons[reason];
        if (close_reason === undefined) {
            throw new Error("InvalidNativeResult");
        }
        return Object.freeze({
            close_reason,
            error: this.failure,
            peers_connected: !this.settled && this.channel?.readyState === "open" ? 1 : 0,
            phase: this.phase,
            piece_count: exports.zt_seed_piece_count(),
            total_bytes: exports.zt_seed_total_bytes(),
            tracker_error: null,
            uploaded_bytes: exports.zt_seed_uploaded_bytes(),
            verified_bytes: exports.zt_seed_verified_bytes(),
        });
    }

    close(): void {
        if (!this.settled) {
            this.phase = "closed";
            this.fail(new Error("Canceled"));
        }
    }

    fail(cause: unknown): void {
        if (this.settled) {
            return;
        }
        const result = capture<never>(() => {
            throw cause;
        });
        this.failure = Object.freeze(
            result.error ?? ({ cause, code: "NativeFailure", message: "NativeFailure" } as const)
        );
        if (this.phase !== "closed") {
            this.phase = "failed";
        }
        this.settled = true;
        this.core.exports.zt_seed_cancel();
        if (this.pending === 2) {
            this.core.exports.zt_seed_ack_output(0, this.core.now());
            this.pending = 0;
        }
        const failed = { data: null, error: this.failure } as const;
        this.resolve_ready(failed);
        this.resolve_completion(failed);
        this.cleanup();
    }

    private finish_closed(): void {
        if (this.settled) {
            return;
        }
        this.phase = "closed";
        this.settled = true;
        if (this.pending === 2) {
            this.core.exports.zt_seed_ack_output(0, this.core.now());
            this.pending = 0;
        }
        this.resolve_completion({ data: this.snapshot(), error: null });
        this.cleanup();
    }

    private cleanup(): void {
        clearInterval(this.timer);
        clearTimeout(this.scheduled);
        this.options.signal?.removeEventListener("abort", this.abort);
        this.queue.clear();
        const { channel } = this;
        if (channel) {
            channel.removeEventListener("message", this.message);
            channel.removeEventListener("open", this.wake);
            channel.removeEventListener("bufferedamountlow", this.wake);
            channel.removeEventListener("error", this.channel_error);
            channel.removeEventListener("close", this.channel_closed);
            channel.close();
        }
    }

    private readonly abort = (): void => {
        this.close();
    };
    private readonly wake = (): void => {
        this.launch();
    };
    private readonly channel_error = (event: Event): void => {
        const error =
            typeof RTCErrorEvent !== "undefined" && event instanceof RTCErrorEvent
                ? event.error
                : undefined;
        if (error?.errorDetail === "sctp-failure" && error.sctpCauseCode === sctp_user_abort_code) {
            this.channel_closed();
            return;
        }
        this.fail(error ?? new Error("NativeFailure"));
    };
    private readonly tick = (): void => {
        try {
            this.core.check(this.core.exports.zt_seed_tick(this.core.now()));
            this.launch();
        } catch (cause) {
            this.fail(cause);
        }
    };
    private readonly channel_closed = (): void => {
        try {
            this.drain_on_close();
            this.core.check(this.core.exports.zt_seed_end_input(this.core.now()));
            this.finish_closed();
        } catch (cause) {
            this.fail(cause);
        }
    };

    private drain_on_close(): void {
        const { core } = this;
        const { exports } = core;
        for (let turns = 0; turns < 36; turns += 1) {
            const chunk = this.queue.peek(exports.zt_seed_input_capacity());
            if (!chunk) {
                return;
            }
            core.view(exports.zt_seed_input_ptr(), chunk.byteLength).set(chunk);
            const status = exports.zt_seed_end_feed(chunk.byteLength, core.now());
            const consumed = exports.zt_seed_consumed();
            if (consumed > 0) {
                this.queue.consume(consumed);
            }
            core.check(status);
            if (consumed === 0) {
                throw new Error("InvalidEngineRequest");
            }
        }
        if (this.queue.peek(1)) {
            throw new Error("InputTooLarge");
        }
    }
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

    private async read(): Promise<void> {
        const { core } = this;
        const { exports } = core;
        this.pending = 1;
        let success = false;
        try {
            await this.options.storage.read(
                exports.zt_seed_read_offset(),
                core.view(exports.zt_seed_read_ptr(), exports.zt_seed_read_len())
            );
            success = true;
        } catch (cause) {
            this.fail(cause);
        }
        const status = exports.zt_seed_ack_read(success ? 1 : 0, core.now());
        this.pending = 0;
        if (!this.settled) {
            core.check(status);
        }
    }

    private begin_read(): void {
        this.read().then(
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

    private send(): boolean {
        const { core, channel } = this;
        this.pending = 2;
        if (channel?.readyState !== "open" || channel.bufferedAmount >= 262_144) {
            return false;
        }
        const { exports } = core;
        channel.send(core.view(exports.zt_seed_output_ptr(), exports.zt_seed_output_len()));
        core.check(exports.zt_seed_ack_output(1, core.now()));
        this.pending = 0;
        return true;
    }

    private feed(): boolean {
        const { core } = this;
        const { exports } = core;
        const chunk = this.queue.peek(exports.zt_seed_input_capacity());
        if (!chunk) {
            return false;
        }
        core.view(exports.zt_seed_input_ptr(), chunk.byteLength).set(chunk);
        const status = exports.zt_seed_feed(chunk.byteLength, core.now());
        const consumed = exports.zt_seed_consumed();
        if (consumed > 0) {
            this.queue.consume(consumed);
        }
        core.check(status);
        if (consumed === 0 && exports.zt_seed_action() === 0) {
            throw new Error("InvalidEngineRequest");
        }
        return true;
    }

    private step(): boolean {
        const action = this.core.exports.zt_seed_action();
        if (action === 0) {
            return this.feed();
        }
        if (action === 1) {
            this.begin_read();
            return false;
        }
        if (action === 2) {
            return this.send();
        }
        if (action === 3) {
            this.phase = "waiting";
            this.resolve_ready({ data: undefined, error: null });
            return false;
        }
        if (action === 4) {
            this.finish_closed();
            return false;
        }
        if (action === 5) {
            throw this.core.error();
        }
        throw new Error("InvalidEngineRequest");
    }

    private launch(): void {
        if (this.settled || this.pumping) {
            return;
        }
        this.pumping = true;
        let reschedule = false;
        try {
            for (let turns = 0; turns < 64 && !this.settled; turns += 1) {
                if (!this.step()) {
                    return;
                }
            }
            reschedule = true;
        } catch (cause) {
            this.fail(cause);
        } finally {
            if (this.pending !== 1) {
                this.pumping = false;
            }
            if (reschedule && !this.settled && this.scheduled === undefined) {
                this.scheduled = setTimeout(() => {
                    this.scheduled = undefined;
                    this.launch();
                }, 0);
            }
        }
    }
}
