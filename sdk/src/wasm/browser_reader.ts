import { validate_source } from "../codec";
import { capture_async } from "../result";
import type { BrowserReaderOptions, BrowserVerifiedReader } from "./browser_reader_types";
import { BrowserSeedCore } from "./browser_seed_abi";
import type { BrowserSeedStorage } from "./browser_seed_types";

const read_bytes_max = 1024 * 1024;

type ReaderExports = Readonly<{
    zt_reader_begin(index: number, timeout_ms: number, now_ms: bigint): number;
    zt_reader_verified_ptr(): number;
    zt_reader_verified_len(): number;
}>;

function reader_exports(core: BrowserSeedCore): ReaderExports {
    const exports = core.exports as unknown as ReaderExports;
    for (const name of [
        "zt_reader_begin",
        "zt_reader_verified_ptr",
        "zt_reader_verified_len",
    ] as const) {
        if (typeof exports[name] !== "function") {
            throw new Error("InvalidWasmExports");
        }
    }
    return exports;
}

function checked_options(options: unknown) {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
    const { torrent, signal, timeout_ms = 30_000 } = options as BrowserReaderOptions;
    const storage: unknown = Reflect.get(options, "storage");
    validate_source(torrent);
    if (typeof storage !== "object" || storage === null) {
        throw new TypeError("InvalidStorage");
    }
    const stored_read: unknown = Reflect.get(storage, "read");
    if (typeof stored_read !== "function") {
        throw new TypeError("InvalidStorage");
    }
    const read = (offset: bigint, destination: Uint8Array<ArrayBuffer>): Promise<void> =>
        stored_read.call(storage, offset, destination);
    if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
    if (signal !== undefined && !(signal instanceof AbortSignal)) {
        throw new TypeError("InvalidAbortSignal");
    }
    return { read, signal, timeout_ms, torrent: new Uint8Array(torrent) };
}

class VerifiedReader implements BrowserVerifiedReader {
    readonly metadata;
    private readonly core: BrowserSeedCore;
    private readonly storage: BrowserSeedStorage;
    private readonly timeout_ms: number;
    private readonly signal: AbortSignal | undefined;
    private readonly exports: ReaderExports;
    private busy: boolean;
    private failure: Error | undefined;
    private readonly stopped: Promise<Error>;
    private stop!: (cause: Error) => void;

    constructor(
        core: BrowserSeedCore,
        storage: BrowserSeedStorage,
        timeout_ms: number,
        signal?: AbortSignal
    ) {
        this.busy = false;
        this.core = core;
        this.storage = storage;
        this.timeout_ms = timeout_ms;
        this.signal = signal;
        this.metadata = core.metadata();
        this.exports = reader_exports(core);
        this.stopped = new Promise((resolve) => {
            this.stop = resolve;
        });
        signal?.addEventListener("abort", this.abort, { once: true });
        if (signal?.aborted) {
            this.abort();
        }
    }

    private readonly abort = (): void => {
        this.cancel(new Error("Canceled"));
    };

    private cancel(cause: Error): void {
        if (!this.failure) {
            this.failure = cause;
            this.core.exports.zt_seed_cancel();
            this.signal?.removeEventListener("abort", this.abort);
            this.stop(cause);
        }
    }

    close() {
        this.abort();
        return Promise.resolve({ data: undefined, error: null } as const);
    }

    read(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>) {
        return capture_async(async () => {
            this.validate_read(offset_bytes, destination);
            this.busy = true;
            const timer = setTimeout(() => this.cancel(new Error("Timeout")), this.timeout_ms);
            const operation = this.read_range(offset_bytes, destination).finally(() => {
                this.busy = false;
                clearTimeout(timer);
            });
            await Promise.race([
                operation,
                this.stopped.then((cause) => {
                    throw cause;
                }),
            ]);
        });
    }

    private validate_read(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): void {
        if (this.failure) {
            throw this.failure;
        }
        if (this.busy) {
            throw new Error("EngineBusy");
        }
        validate_source(destination);
        if (destination.byteLength > read_bytes_max) {
            throw new RangeError("InputTooLarge");
        }
        if (
            typeof offset_bytes !== "bigint" ||
            offset_bytes < 0n ||
            offset_bytes + BigInt(destination.byteLength) > this.metadata.length_bytes
        ) {
            throw new RangeError("InvalidReadRange");
        }
    }

    private read_range(offset: bigint, destination: Uint8Array<ArrayBuffer>): Promise<void> {
        return new Promise((resolve, reject) => {
            let written = 0;
            const deadline_ms = this.core.now() + BigInt(this.timeout_ms);
            const step = (): void => {
                if (written === destination.byteLength) {
                    resolve();
                    return;
                }
                this.read_part(offset, destination, written, deadline_ms).then((length) => {
                    offset += BigInt(length);
                    written += length;
                    queueMicrotask(step);
                }, reject);
            };
            step();
        });
    }

    private async read_part(
        offset: bigint,
        destination: Uint8Array<ArrayBuffer>,
        written: number,
        deadline_ms: bigint
    ): Promise<number> {
        if (this.failure) {
            throw this.failure;
        }
        const piece_bytes = this.metadata.piece_length_bytes;
        const index = Number(offset / piece_bytes);
        const now_ms = this.core.now();
        if (now_ms >= deadline_ms) {
            this.cancel(new Error("Timeout"));
            throw this.failure;
        }
        this.core.check(this.exports.zt_reader_begin(index, Number(deadline_ms - now_ms), now_ms));
        await this.fill_piece();
        if (this.failure) {
            throw this.failure;
        }
        const verified = this.core.view(
            this.exports.zt_reader_verified_ptr(),
            this.exports.zt_reader_verified_len()
        );
        const begin = Number(offset % piece_bytes);
        const length = Math.min(verified.byteLength - begin, destination.byteLength - written);
        if (length <= 0) {
            throw new Error("InvalidWasmExports");
        }
        destination.set(verified.subarray(begin, begin + length), written);
        return length;
    }

    private async fill_piece(): Promise<void> {
        const { exports } = this.core;
        try {
            await this.storage.read(
                exports.zt_seed_read_offset(),
                this.core.view(exports.zt_seed_read_ptr(), exports.zt_seed_read_len())
            );
        } catch (cause) {
            exports.zt_seed_ack_read(0, this.core.now());
            throw cause;
        }
        this.core.check(exports.zt_seed_ack_read(1, this.core.now()));
    }
}

export function create_wasm_verified_reader(binary: BufferSource, options: BrowserReaderOptions) {
    return capture_async(async (): Promise<BrowserVerifiedReader> => {
        const captured = checked_options(options);
        if (captured.signal?.aborted) {
            throw new Error("Canceled");
        }
        const core = await BrowserSeedCore.create(
            binary,
            captured.torrent,
            new Uint8Array(20),
            captured.timeout_ms,
            true
        );
        if (captured.signal?.aborted) {
            throw new Error("Canceled");
        }
        const reader = new VerifiedReader(core, captured, captured.timeout_ms, captured.signal);
        return Object.freeze({
            close: () => reader.close(),
            metadata: reader.metadata,
            read: (offset: bigint, destination: Uint8Array<ArrayBuffer>) =>
                reader.read(offset, destination),
        });
    });
}
