import { native_error } from "./result";
import type { DhtSnapshot } from "./types";

const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["disabled", "looking_up", "announcing", "waiting", "stopped"] as const;

export const disabled_dht: DhtSnapshot = Object.freeze({
    announces: 0,
    enabled: false,
    error: null,
    failures: 0,
    lookups: 0,
    phase: "disabled",
});

export function decode_dht(
    bytes: Uint8Array,
    view: DataView,
    transfer_error_len: number,
    header_bytes = 164
): DhtSnapshot {
    const enabled = view.getUint32(136, true);
    const phase = phases[view.getUint32(156, true)];
    const status = view.getUint32(152, true);
    const length = view.getUint32(160, true);
    if (
        enabled > 1 ||
        !phase ||
        (phase !== "disabled") !== (enabled === 1) ||
        length > 128 ||
        (length !== 0) !== (status !== 0)
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const start = header_bytes + transfer_error_len + view.getUint32(132, true);
    if (bytes.byteLength !== start + length) {
        throw new Error("InvalidEngineLength");
    }
    return Object.freeze({
        announces: view.getUint32(144, true),
        enabled: enabled === 1,
        error: status === 0 ? null : native_error(status, decoder.decode(bytes.subarray(start))),
        failures: view.getUint32(148, true),
        lookups: view.getUint32(140, true),
        phase,
    });
}
