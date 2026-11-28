import { checked_counter, checked_identity, checked_text } from "./tracker_codec";

export type ResponderStats = Readonly<{ uploaded_bytes: bigint }>;
export type ResponderEvent = "started" | "update" | "stopped";
export type ResponderReply =
    | Readonly<{ kind: "offer"; sdp: string }>
    | Readonly<{ kind: "update"; interval_ms: number | null }>
    | Readonly<{ kind: "ignored" }>
    | Readonly<{ kind: "failure"; reason: string }>;

export interface ResponderCodec {
    answer(sdp: string, stats: ResponderStats): string;
    reply(source: string): ResponderReply;
    status(event: ResponderEvent, stats: ResponderStats): string;
}

type SignalMemory = Readonly<{
    exports: object;
    view(pointer: number, length: number): Uint8Array<ArrayBuffer>;
}>;

type ResponderExports = Readonly<{
    zt_signal_identity_ptr(): number;
    zt_signal_input_ptr(): number;
    zt_signal_input_capacity(): number;
    zt_signal_seed_init(): number;
    zt_signal_seed_status(event: number, uploaded_bytes: bigint): number;
    zt_signal_seed_reply(length: number): number;
    zt_signal_seed_answer(length: number, uploaded_bytes: bigint): number;
    zt_signal_output_ptr(): number;
    zt_signal_output_len(): number;
    zt_signal_result_ptr(): number;
    zt_signal_result_len(): number;
    zt_signal_result_kind(): number;
    zt_signal_interval_ms(): number;
    zt_signal_error_ptr(): number;
    zt_signal_error_len(): number;
}>;

const functions = [
    "zt_signal_identity_ptr",
    "zt_signal_input_ptr",
    "zt_signal_input_capacity",
    "zt_signal_seed_init",
    "zt_signal_seed_status",
    "zt_signal_seed_reply",
    "zt_signal_seed_answer",
    "zt_signal_output_ptr",
    "zt_signal_output_len",
    "zt_signal_result_ptr",
    "zt_signal_result_len",
    "zt_signal_result_kind",
    "zt_signal_interval_ms",
    "zt_signal_error_ptr",
    "zt_signal_error_len",
] as const;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const hash_pattern = /^[\da-f]{40}$/iu;

export class BrowserResponderCodec implements ResponderCodec {
    private readonly core: SignalMemory;
    private readonly exports: ResponderExports;

    constructor(core: SignalMemory, info_hash: string, peer_id: Uint8Array) {
        if (typeof info_hash !== "string" || !hash_pattern.test(info_hash)) {
            throw new TypeError("InvalidTrackerIdentity");
        }
        for (const name of functions) {
            if (typeof Reflect.get(core.exports, name) !== "function") {
                throw new Error("InvalidWasmExports");
            }
        }
        this.core = core;
        this.exports = core.exports as ResponderExports;
        if (this.exports.zt_signal_input_capacity() !== 65_536) {
            throw new Error("InvalidWasmExports");
        }
        const peer = checked_identity(peer_id);
        const bytes = core.view(this.exports.zt_signal_identity_ptr(), 60);
        bytes.fill(0);
        for (let index = 0; index < 20; index += 1) {
            bytes[index] = Number.parseInt(info_hash.slice(index * 2, index * 2 + 2), 16);
        }
        bytes.set(peer, 20);
        this.check(this.exports.zt_signal_seed_init());
    }

    private check(status: number): void {
        if (status === 0) {
            return;
        }
        const length = this.exports.zt_signal_error_len();
        if (length > 256) {
            throw new Error("InvalidAbiLength");
        }
        throw new Error(decoder.decode(this.core.view(this.exports.zt_signal_error_ptr(), length)));
    }

    private write(source: string, maximum: number): number {
        checked_text(source, maximum);
        const destination = this.core.view(this.exports.zt_signal_input_ptr(), maximum);
        const { read, written } = encoder.encodeInto(source, destination);
        if (read !== source.length) {
            throw new RangeError("InputTooLarge");
        }
        return written;
    }

    private output(): string {
        const length = this.exports.zt_signal_output_len();
        if (length < 1 || length > 65_536) {
            throw new Error("InvalidAbiLength");
        }
        return decoder.decode(this.core.view(this.exports.zt_signal_output_ptr(), length));
    }

    status(event: ResponderEvent, stats: ResponderStats): string {
        const code = { started: 1, stopped: 3, update: 2 }[event];
        if (code === undefined) {
            throw new Error("InvalidEngineRequest");
        }
        this.check(this.exports.zt_signal_seed_status(code, checked_counter(stats.uploaded_bytes)));
        return this.output();
    }

    answer(sdp: string, stats: ResponderStats): string {
        const length = this.write(sdp, 32_768);
        this.check(
            this.exports.zt_signal_seed_answer(length, checked_counter(stats.uploaded_bytes))
        );
        return this.output();
    }

    reply(source: string): ResponderReply {
        this.check(this.exports.zt_signal_seed_reply(this.write(source, 65_536)));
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
        if (kind !== 3 && kind !== 4) {
            throw new Error("InvalidEngineRequest");
        }
        const length = this.exports.zt_signal_result_len();
        if (length > (kind === 4 ? 32_768 : 256)) {
            throw new Error("InvalidAbiLength");
        }
        const value = decoder.decode(this.core.view(this.exports.zt_signal_result_ptr(), length));
        return kind === 4
            ? Object.freeze({ kind: "offer", sdp: value })
            : Object.freeze({ kind: "failure", reason: value });
    }
}
