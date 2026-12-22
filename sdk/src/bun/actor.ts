import { CString, dlopen, JSCallback, toArrayBuffer } from "bun:ffi";
import { validate_bytes } from "../codec";
import type { EngineCommand } from "../engine_codec";
import { engine_request_bytes_max } from "../engine_codec";
import { resolve_native_library } from "../native_path";
import { create_native_engine_with, type NativeEngine } from "../native_trust";
import type { Result } from "../result";
import { capture_async, native_error } from "../result";
import type { EngineCapacity } from "../types";

const requests_max = 8;
const notified_poll_ms = 1000;
const exit_shutdown_ms = 5000;
const request_id_max = 0xff_ff_ff_fe;
const close_request_id = 0xff_ff_ff_ff;
const inline_operations: ReadonlySet<number> = new Set([2, 85, 86, 87, 88, 117]);
export const slow_command_ms = 10_000;
type Pending = {
    prepare(bytes: Uint8Array): () => void;
    reject(cause: unknown): void;
    closes: boolean;
    watch: CommandWatch;
};

type CommandWatch = {
    readonly operation: number;
    readonly started_ms: number;
    timer: ReturnType<typeof setTimeout> | undefined;
    reported: boolean;
};

function is_engine_busy(cause: unknown): boolean {
    return (
        typeof cause === "object" &&
        cause !== null &&
        "code" in cause &&
        cause.code === "EngineBusy"
    );
}

function operation_of(source: Uint8Array): number {
    return source.byteLength >= 8
        ? new DataView(source.buffer, source.byteOffset, source.byteLength).getUint32(4, true)
        : 0;
}

function watch_command(operation: number): CommandWatch {
    const watch: CommandWatch = {
        operation,
        reported: false,
        started_ms: performance.now(),
        timer: undefined,
    };
    watch.timer = setTimeout(() => {
        watch.timer = undefined;
        watch.reported = true;
        console.error(
            `zigtorrent: native operation ${operation} still running after ${slow_command_ms} ms`
        );
    }, slow_command_ms);
    watch.timer.unref?.();
    return watch;
}

function settle_watch(watch: CommandWatch, outcome: "finished" | "abandoned"): void {
    if (watch.timer !== undefined) {
        clearTimeout(watch.timer);
        watch.timer = undefined;
    }
    if (watch.reported) {
        const elapsed_ms = Math.round(performance.now() - watch.started_ms);
        console.error(
            `zigtorrent: native operation ${watch.operation} ${outcome} after ${elapsed_ms} ms`
        );
    }
}

function load(path: string) {
    return dlopen(path, {
        zt_async_abort: { args: ["u32"], returns: "u32" },
        zt_async_error_len: { args: ["u32", "u32"], returns: "u32" },
        zt_async_error_ptr: { args: ["u32", "u32"], returns: "ptr" },
        zt_async_notify: { args: ["u32", "ptr"], returns: "u32" },
        zt_async_open: { args: [], returns: "u32" },
        zt_async_poll: { args: ["u32"], returns: "u32" },
        zt_async_release: { args: ["u32", "u32"], returns: "u32" },
        zt_async_result_len: { args: ["u32", "u32"], returns: "u32" },
        zt_async_result_ptr: { args: ["u32", "u32"], returns: "ptr" },
        zt_async_shutdown: { args: ["u32", "u32"], returns: "u32" },
        zt_async_status: { args: ["u32", "u32"], returns: "u32" },
        zt_async_submit: { args: ["u32", "u32", "buffer", "buffer_length"], returns: "u32" },
        zt_async_token: { args: [], returns: "u32" },
        zt_engine_release: { args: ["u32"], returns: "u32" },
        zt_engine_result_len: { args: ["u32"], returns: "u32" },
        zt_engine_result_ptr: { args: ["u32"], returns: "ptr" },
        zt_engine_status: { args: ["u32"], returns: "u32" },
        zt_engine_try_begin: { args: ["buffer", "buffer_length"], returns: "u32" },
    });
}

type Library = ReturnType<typeof load>;

const loaded_libraries = new Map<string, Library>();

function process_library(path: string): Library {
    const cached = loaded_libraries.get(path);
    if (cached) {
        return cached;
    }
    const library = load(path);
    loaded_libraries.set(path, library);
    return library;
}
type Waiter = { resume(): void; reject(cause: unknown): void };

class Actor {
    readonly library: Library;
    readonly token: number;
    readonly pending = new Map<number, Pending>();
    readonly waiting: Waiter[] = [];
    next_id = 1;
    timer: ReturnType<typeof setTimeout> | undefined;
    notifier: JSCallback | undefined;
    closed: boolean;
    cleanup:
        | {
              id: number | null;
              closes: boolean;
              settle?: () => void;
              reject?: (cause: unknown) => void;
          }
        | undefined;
    fault: unknown;
    readonly exit = () => {
        if (this.closed) {
            return;
        }
        const ffi = this.library.symbols;
        ffi.zt_async_notify(this.token, null);
        const status = ffi.zt_async_shutdown(this.token, exit_shutdown_ms);
        if (status !== 0) {
            this.fault = native_error(status, "");
            this.closed = true;
            return;
        }
        this.dispose();
    };

    constructor(path: string) {
        this.closed = false;
        this.library = process_library(path);
        const status = this.library.symbols.zt_async_open();
        if (status !== 0) {
            throw native_error(status, "");
        }
        this.token = this.library.symbols.zt_async_token();
        this.notifier = this.register_notifier();
        process.once("exit", this.exit);
    }

    register_notifier(): JSCallback | undefined {
        const callback = new JSCallback(() => this.notified(), {
            args: [],
            returns: "void",
            threadsafe: true,
        });
        if (this.library.symbols.zt_async_notify(this.token, callback.ptr) !== 0) {
            callback.close();
            return undefined;
        }
        return callback;
    }

    notified(): void {
        if (this.closed || this.cleanup !== undefined) {
            return;
        }
        if (this.timer !== undefined) {
            clearTimeout(this.timer);
            this.timer = undefined;
        }
        this.poll();
    }

    dispose(): void {
        if (this.closed) {
            return;
        }
        this.closed = true;
        if (this.timer !== undefined) {
            clearTimeout(this.timer);
            this.timer = undefined;
        }
        process.removeListener("exit", this.exit);
        this.notifier?.close();
        this.notifier = undefined;
    }

    abort(): Promise<void> {
        if (this.closed) {
            return Promise.resolve();
        }
        const status = this.library.symbols.zt_async_abort(this.token);
        for (const pending of this.pending.values()) {
            settle_watch(pending.watch, "abandoned");
            pending.reject(new Error("EngineClosed"));
        }
        this.pending.clear();
        this.reject_waiting(new Error("EngineClosed"));
        if (status !== 0 && native_error(status, "").code === "EngineBusy") {
            return new Promise((resolve) => {
                this.cleanup = { closes: true, id: null, settle: resolve };
                this.schedule();
            });
        }
        if (status !== 0) {
            this.fail(native_error(status, ""));
            return Promise.resolve();
        }
        this.dispose();
        return Promise.resolve();
    }

    fail(cause: unknown): void {
        this.fault = cause;
        this.cleanup?.reject?.(cause);
        this.cleanup = undefined;
        for (const pending of this.pending.values()) {
            settle_watch(pending.watch, "abandoned");
            pending.reject(cause);
        }
        this.pending.clear();
        this.reject_waiting(cause);
    }

    reject_waiting(cause: unknown): void {
        for (const waiter of this.waiting.splice(0)) {
            waiter.reject(cause);
        }
    }

    wake(): void {
        if (this.pending.size < requests_max - 1) {
            this.waiting.shift()?.resume();
        }
    }

    schedule(): void {
        if (
            this.fault === undefined &&
            this.timer === undefined &&
            (this.pending.size > 0 || this.cleanup !== undefined)
        ) {
            const notified = this.notifier !== undefined && this.cleanup === undefined;
            this.timer = setTimeout(
                () => {
                    this.timer = undefined;
                    this.poll();
                },
                notified ? notified_poll_ms : 1
            );
        }
    }

    poll(): void {
        if (this.library.symbols.zt_async_token() !== this.token) {
            this.fail(new Error("EngineClosed"));
            return;
        }
        if (this.cleanup !== undefined) {
            const { cleanup } = this;
            const status =
                cleanup.id === null
                    ? this.library.symbols.zt_async_abort(this.token)
                    : this.library.symbols.zt_async_release(this.token, cleanup.id);
            if (status === 0) {
                this.cleanup = undefined;
                if (cleanup.closes) {
                    this.dispose();
                }
                cleanup.settle?.();
            } else if (native_error(status, "").code !== "EngineBusy") {
                this.fail(native_error(status, ""));
            }
            this.schedule();
            return;
        }
        for (let index = 0; index < requests_max && !this.closed; index += 1) {
            const id = this.library.symbols.zt_async_poll(this.token);
            if (id === 0) {
                break;
            }
            const pending = this.pending.get(id);
            if (!pending) {
                this.abort();
                return;
            }
            this.pending.delete(id);
            this.complete(id, pending);
            this.wake();
            if (this.cleanup !== undefined) {
                break;
            }
        }
        this.schedule();
    }

    complete(id: number, pending: Pending): void {
        settle_watch(pending.watch, "finished");
        let settle: (() => void) | undefined;
        const ffi = this.library.symbols;
        try {
            const status = ffi.zt_async_status(this.token, id);
            if (status !== 0) {
                const pointer = ffi.zt_async_error_ptr(this.token, id);
                const length = ffi.zt_async_error_len(this.token, id);
                const message =
                    pointer === null || length === 0 ? "" : String(new CString(pointer, 0, length));
                throw native_error(status, message);
            }
            const pointer = ffi.zt_async_result_ptr(this.token, id);
            const length = ffi.zt_async_result_len(this.token, id);
            if (pointer === null || length === 0) {
                throw new Error("InvalidNativeResult");
            }
            settle = pending.prepare(new Uint8Array(toArrayBuffer(pointer, 0, length)).slice());
        } catch (cause) {
            if (is_engine_busy(cause)) {
                pending.reject(cause);
            } else {
                settle = () => pending.reject(cause);
            }
        } finally {
            const released = ffi.zt_async_release(this.token, id);
            if (released === 0) {
                if (pending.closes) {
                    this.dispose();
                }
                settle?.();
            } else {
                this.cleanup = { closes: pending.closes, id, reject: pending.reject, settle };
            }
        }
    }

    take_id(): number {
        let id = this.next_id;
        while (this.pending.has(id)) {
            id = id >= request_id_max ? 1 : id + 1;
        }
        this.next_id = id >= request_id_max ? 1 : id + 1;
        return id;
    }

    command<T>(source: Uint8Array, decode: (bytes: Uint8Array) => T): Promise<T> {
        return this.enqueue(source, decode, false);
    }

    inline_result<T>(source: Uint8Array, decode: (bytes: Uint8Array) => T): Promise<T> | undefined {
        const operation = operation_of(source);
        if (!inline_operations.has(operation) || this.pending.size > 0 || this.waiting.length > 0) {
            return undefined;
        }
        const ffi = this.library.symbols;
        const lease = ffi.zt_engine_try_begin(source, source);
        if (lease === 0) {
            return undefined;
        }
        let bytes: Uint8Array | undefined;
        try {
            const pointer = ffi.zt_engine_result_ptr(lease);
            const length = ffi.zt_engine_result_len(lease);
            if (ffi.zt_engine_status(lease) === 0 && pointer !== null && length !== 0) {
                bytes = new Uint8Array(toArrayBuffer(pointer, 0, length)).slice();
            }
        } finally {
            ffi.zt_engine_release(lease);
        }
        if (bytes === undefined) {
            return undefined;
        }
        try {
            return Promise.resolve(decode(bytes));
        } catch (cause) {
            return Promise.reject(cause);
        }
    }

    enqueue<T>(source: Uint8Array, decode: (bytes: Uint8Array) => T, resumed: boolean): Promise<T> {
        if (this.fault !== undefined) {
            return Promise.reject(this.fault);
        }
        if (this.closed || this.cleanup !== undefined) {
            return Promise.reject(new Error("EngineClosed"));
        }
        validate_bytes(source, engine_request_bytes_max);
        const closes = operation_of(source) === 6;
        if (closes && this.pending.size >= requests_max) {
            return Promise.reject(new Error("QueueFull"));
        }
        const inline = this.inline_result(source, decode);
        if (inline !== undefined) {
            return inline;
        }
        const queued = !(closes || resumed) && this.waiting.length > 0;
        if (!closes && (queued || this.pending.size >= requests_max - 1)) {
            return new Promise<void>((resume, reject) => {
                const waiter = { reject, resume };
                if (resumed) {
                    this.waiting.unshift(waiter);
                } else {
                    this.waiting.push(waiter);
                }
            }).then(() => this.enqueue(source, decode, true));
        }
        const id = closes ? close_request_id : this.take_id();
        const promise = new Promise<T>((resolve, reject) => {
            const watch = watch_command(operation_of(source));
            this.pending.set(id, {
                closes,
                prepare(bytes) {
                    const value = decode(bytes);
                    return () => resolve(value);
                },
                reject,
                watch,
            });
            const status = this.library.symbols.zt_async_submit(this.token, id, source, source);
            if (status !== 0) {
                settle_watch(watch, "abandoned");
                this.pending.delete(id);
                reject(native_error(status, ""));
                this.wake();
            }
        });
        this.schedule();
        return promise;
    }
}

export function open_bun_command(library_path?: string | URL): {
    command: EngineCommand;
    abort(): Promise<void>;
} {
    const actor = new Actor(resolve_native_library(library_path));
    return {
        abort: () => actor.abort(),
        command: (source, decode) => actor.command(source, decode),
    };
}

export function create_bun_engine(
    library_path?: string | URL,
    capacity?: number | EngineCapacity
): Promise<Result<NativeEngine>> {
    return capture_async(async () => {
        const { abort, command } = open_bun_command(library_path);
        try {
            return await create_native_engine_with(command, capacity);
        } catch (cause) {
            await abort();
            throw cause;
        }
    });
}

export type { NativeEngine, NativeTlsTrust } from "../native_trust";
