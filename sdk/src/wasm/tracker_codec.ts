import { validate_bytes } from "../codec";
import type { BrowserCore } from "./browser_abi";

export type TrackerStats = Readonly<{ left_bytes: bigint | null; downloaded_bytes: bigint }>;
export type TrackerEvent = "update" | "completed" | "stopped";
export type TrackerReply =
    | Readonly<{ kind: "answer"; sdp: string }>
    | Readonly<{ kind: "update"; interval_ms: number | null }>
    | Readonly<{ kind: "ignored" }>
    | Readonly<{ kind: "failure"; reason: string }>;

export interface TrackerCodec {
    announce(sdp: string): string;
    reply(source: string): TrackerReply;
    status(event: TrackerEvent, stats: TrackerStats): string;
}

type SignalExports = Readonly<{
    zt_signal_identity_ptr(): number;
    zt_signal_input_ptr(): number;
    zt_signal_input_capacity(): number;
    zt_signal_init(): number;
    zt_signal_offer(length: number, left_bytes: bigint): number;
    zt_signal_offer_unknown(length: number): number;
    zt_signal_status(event: number, left_bytes: bigint, downloaded_bytes: bigint): number;
    zt_signal_status_unknown(event: number, downloaded_bytes: bigint): number;
    zt_signal_reply(length: number): number;
    zt_signal_output_ptr(): number;
    zt_signal_output_len(): number;
    zt_signal_result_ptr(): number;
    zt_signal_result_len(): number;
    zt_signal_result_kind(): number;
    zt_signal_interval_ms(): number;
    zt_signal_remote_peer_ptr(): number;
    zt_signal_error_ptr(): number;
    zt_signal_error_len(): number;
}>;

const function_names = [
    "zt_signal_identity_ptr",
    "zt_signal_input_ptr",
    "zt_signal_input_capacity",
    "zt_signal_init",
    "zt_signal_offer",
    "zt_signal_offer_unknown",
    "zt_signal_status",
    "zt_signal_status_unknown",
    "zt_signal_reply",
    "zt_signal_output_ptr",
    "zt_signal_output_len",
    "zt_signal_result_ptr",
    "zt_signal_result_len",
    "zt_signal_result_kind",
    "zt_signal_interval_ms",
    "zt_signal_remote_peer_ptr",
    "zt_signal_error_ptr",
    "zt_signal_error_len",
] as const;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const input_bytes_max = 65_536;
const sdp_bytes_max = 32_768;
const counter_max = 9_007_199_254_740_991n;
const info_hash_pattern = /^[\da-f]{40}$/iu;

function checked_exports(core: BrowserCore): SignalExports {
    for (const name of function_names) {
        if (typeof Reflect.get(core.exports, name) !== "function") {
            throw new Error("InvalidWasmExports");
        }
    }
    const exports = core.exports as unknown as SignalExports;
    if (exports.zt_signal_input_capacity() !== input_bytes_max) {
        throw new Error("InvalidWasmExports");
    }
    return exports;
}

export function checked_counter(value: bigint): bigint {
    if (typeof value !== "bigint" || value < 0n || value > counter_max) {
        throw new RangeError("TrackerCounterTooLarge");
    }
    return value;
}

export function checked_identity(bytes: Uint8Array): Uint8Array<ArrayBuffer> {
    validate_bytes(bytes, 20);
    const owned = new Uint8Array(bytes);
    if (owned.byteLength !== 20) {
        throw new RangeError("InvalidTrackerIdentity");
    }
    return owned;
}

export function checked_text(value: string, length_max: number): void {
    if (typeof value !== "string" || value.length > length_max) {
        throw new RangeError("InputTooLarge");
    }
    for (let index = 0; index < value.length; index += 1) {
        const code = value.charCodeAt(index);
        if (code >= 0xdc_00 && code <= 0xdf_ff) {
            throw new TypeError("InvalidJson");
        }
        if (code >= 0xd8_00 && code <= 0xdb_ff) {
            index += 1;
            const next = value.charCodeAt(index);
            if (!(next >= 0xdc_00 && next <= 0xdf_ff)) {
                throw new TypeError("InvalidJson");
            }
        }
    }
}

export class BrowserTrackerCodec implements TrackerCodec {
    private readonly core: BrowserCore;
    private readonly exports: SignalExports;
    private readonly total_bytes: bigint | null;

    constructor(
        core: BrowserCore,
        info_hash: string,
        peer_id: Uint8Array,
        offer_id: Uint8Array,
        total_bytes: bigint | null
    ) {
        if (typeof info_hash !== "string" || !info_hash_pattern.test(info_hash)) {
            throw new TypeError("InvalidTrackerIdentity");
        }
        const peer = checked_identity(peer_id);
        const offer = checked_identity(offer_id);
        this.core = core;
        this.exports = checked_exports(core);
        this.total_bytes = total_bytes === null ? null : checked_counter(total_bytes);
        const bytes = core.view(this.exports.zt_signal_identity_ptr(), 60);
        for (let index = 0; index < 20; index += 1) {
            bytes[index] = Number.parseInt(info_hash.slice(index * 2, index * 2 + 2), 16);
        }
        bytes.set(peer, 20);
        bytes.set(offer, 40);
        this.check(this.exports.zt_signal_init());
    }

    private check(status: number): void {
        if (status === 0) {
            return;
        }
        const length = this.exports.zt_signal_error_len();
        if (length > 256) {
            throw new Error("InvalidAbiLength");
        }
        const message = decoder.decode(this.core.view(this.exports.zt_signal_error_ptr(), length));
        throw new Error(message || "NativeFailure");
    }

    private write(source: string, length_max: number): number {
        checked_text(source, length_max);
        const input = this.core.view(this.exports.zt_signal_input_ptr(), length_max);
        const { read, written } = encoder.encodeInto(source, input);
        if (read !== source.length) {
            throw new RangeError("InputTooLarge");
        }
        return written;
    }

    private output(): string {
        const length = this.exports.zt_signal_output_len();
        if (length === 0 || length > input_bytes_max) {
            throw new Error("InvalidAbiLength");
        }
        return decoder.decode(this.core.view(this.exports.zt_signal_output_ptr(), length));
    }

    announce(sdp: string): string {
        const length = this.write(sdp, sdp_bytes_max);
        this.check(
            this.total_bytes === null
                ? this.exports.zt_signal_offer_unknown(length)
                : this.exports.zt_signal_offer(length, this.total_bytes)
        );
        return this.output();
    }

    status(event: TrackerEvent, stats: TrackerStats): string {
        const code = { completed: 2, stopped: 3, update: 1 }[event];
        if (code === undefined) {
            throw new Error("InvalidEngineRequest");
        }
        const { left_bytes, downloaded_bytes } = stats;
        this.check(
            left_bytes === null
                ? this.exports.zt_signal_status_unknown(code, checked_counter(downloaded_bytes))
                : this.exports.zt_signal_status(
                      code,
                      checked_counter(left_bytes),
                      checked_counter(downloaded_bytes)
                  )
        );
        return this.output();
    }

    reply(source: string): TrackerReply {
        this.check(this.exports.zt_signal_reply(this.write(source, input_bytes_max)));
        const kind = this.exports.zt_signal_result_kind();
        if (kind === 0) {
            return Object.freeze({ kind: "ignored" });
        }
        if (kind === 1) {
            return Object.freeze({
                interval_ms: this.exports.zt_signal_interval_ms() || null,
                kind: "update",
            });
        }
        const length = this.exports.zt_signal_result_len();
        if (length > (kind === 2 ? sdp_bytes_max : 256)) {
            throw new Error("InvalidAbiLength");
        }
        const value = decoder.decode(this.core.view(this.exports.zt_signal_result_ptr(), length));
        if (kind === 2) {
            return Object.freeze({ kind: "answer", sdp: value });
        }
        if (kind === 3) {
            return Object.freeze({ kind: "failure", reason: value });
        }
        throw new Error("InvalidEngineRequest");
    }
}
