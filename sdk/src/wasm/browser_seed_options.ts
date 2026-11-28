import { validate_bytes, validate_source } from "../codec";
import type { BrowserSeedOptions, BrowserSeedStorage } from "./browser_seed_types";
import { checked_tracker_options } from "./tracker_options";

export function browser_seed_options(options: unknown) {
    if (typeof options !== "object" || options === null) {
        throw new TypeError("InvalidEngineRequest");
    }
    const { torrent, peer_id, signal, timeout_ms = 30_000 } = options as BrowserSeedOptions;
    const storage: unknown = Reflect.get(options, "storage");
    if (typeof storage !== "object" || storage === null) {
        throw new TypeError("InvalidStorage");
    }
    const read: unknown = Reflect.get(storage, "read");
    if (typeof read !== "function") {
        throw new TypeError("InvalidStorage");
    }
    const network = checked_tracker_options(options);
    if (!Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 60_000) {
        throw new RangeError("InvalidTimeout");
    }
    if (
        signal !== undefined &&
        !(typeof AbortSignal !== "undefined" && signal instanceof AbortSignal)
    ) {
        throw new TypeError("InvalidAbortSignal");
    }
    if (peer_id !== undefined) {
        validate_bytes(peer_id, 20);
    }
    validate_source(torrent);
    const peer =
        peer_id === undefined
            ? crypto.getRandomValues(new Uint8Array(20))
            : new Uint8Array(peer_id);
    if (peer.byteLength !== 20) {
        throw new TypeError("InvalidPeerId");
    }
    const captured_storage: BrowserSeedStorage = Object.freeze({
        read: (offset: bigint, destination: Uint8Array<ArrayBuffer>) =>
            read.call(storage, offset, destination),
    });
    return Object.freeze({
        ...network,
        peer_id: peer,
        signal,
        storage: captured_storage,
        timeout_ms,
        torrent: new Uint8Array(torrent),
    });
}
