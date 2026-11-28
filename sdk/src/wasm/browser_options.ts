import { validate_bytes, validate_source } from "../codec";
import type { BrowserDownloadOptions, BrowserStorage } from "./browser_types";

export type BrowserSourceOptions = Readonly<{
    torrent: Uint8Array<ArrayBuffer>;
    peer_id: Uint8Array<ArrayBuffer>;
    storage: BrowserStorage;
    timeout_ms: number;
    resume_existing: boolean;
    signal?: AbortSignal;
}>;
export type BrowserOptions = BrowserSourceOptions & Readonly<{ channel: RTCDataChannel }>;

export function browser_options(options: BrowserDownloadOptions): BrowserOptions {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
    const { channel } = options;
    if (!(typeof RTCDataChannel !== "undefined" && channel instanceof RTCDataChannel)) {
        throw new TypeError("ExpectedRTCDataChannel");
    }
    if (!channel.ordered || channel.maxRetransmits !== null || channel.maxPacketLifeTime !== null) {
        throw new TypeError("ReliableOrderedChannelRequired");
    }
    if (channel.readyState === "closed" || channel.readyState === "closing") {
        throw new Error("EndOfStream");
    }
    return Object.freeze({ ...browser_source_options(options), channel });
}

export function browser_source_options(
    options: Pick<
        BrowserDownloadOptions,
        "torrent" | "storage" | "peer_id" | "timeout_ms" | "signal" | "resume_existing"
    >
): BrowserSourceOptions {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
    const {
        torrent,
        storage,
        peer_id,
        signal,
        timeout_ms = 30_000,
        resume_existing = false,
    } = options;
    if (typeof resume_existing !== "boolean") {
        throw new TypeError("InvalidResumeOptions");
    }
    const captured_storage = checked_browser_storage(storage, resume_existing);
    if (
        signal !== undefined &&
        !(typeof AbortSignal !== "undefined" && signal instanceof AbortSignal)
    ) {
        throw new TypeError("InvalidAbortSignal");
    }
    if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
    if (peer_id !== undefined) {
        validate_bytes(peer_id, 20);
    }
    validate_source(torrent);
    const owned_peer_id =
        peer_id === undefined
            ? crypto.getRandomValues(new Uint8Array(20))
            : new Uint8Array(peer_id);
    if (owned_peer_id.byteLength !== 20) {
        throw new RangeError("InvalidPeerId");
    }
    return Object.freeze({
        peer_id: owned_peer_id,
        resume_existing,
        signal,
        storage: captured_storage,
        timeout_ms,
        torrent: new Uint8Array(torrent),
    });
}

export function checked_browser_storage(storage: unknown, resume_existing = false): BrowserStorage {
    if (typeof storage !== "object" || storage === null) {
        throw new TypeError("InvalidStorage");
    }
    const write: unknown = Reflect.get(storage, "write");
    const flush: unknown = Reflect.get(storage, "flush");
    if (typeof write !== "function" || typeof flush !== "function") {
        throw new TypeError("InvalidStorage");
    }
    const read_existing: unknown = Reflect.get(storage, "read_existing");
    if (resume_existing && typeof read_existing !== "function") {
        throw new TypeError("ResumeStorageRequired");
    }
    if (read_existing !== undefined && typeof read_existing !== "function") {
        throw new TypeError("InvalidStorage");
    }
    return Object.freeze({
        flush: () => flush.call(storage),
        read_existing:
            typeof read_existing === "function"
                ? (offset: bigint, destination: Uint8Array<ArrayBuffer>) =>
                      read_existing.call(storage, offset, destination)
                : undefined,
        write: (offset: bigint, bytes: Uint8Array<ArrayBuffer>) =>
            write.call(storage, offset, bytes),
    });
}
