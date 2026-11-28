import { native_error } from "./result";
import type { TrackerSnapshot, TrackerSwarm } from "./types";

const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["disabled", "announcing", "waiting", "stopped"] as const;

export const disabled_tracker: TrackerSnapshot = Object.freeze({
    announces: 0,
    enabled: false,
    error: null,
    failures: 0,
    phase: "disabled",
    scrape_failures: 0,
    scrapes: 0,
    swarm: null,
});

function decode_swarm(
    view: DataView,
    scrape: boolean
): Pick<TrackerSnapshot, "scrape_failures" | "scrapes" | "swarm"> {
    if (!scrape) {
        return { scrape_failures: 0, scrapes: 0, swarm: null };
    }
    const present = view.getUint32(180, true);
    const scrapes = view.getUint32(172, true);
    const complete = view.getUint32(184, true);
    const incomplete = view.getUint32(188, true);
    const downloaded = view.getUint32(192, true);
    if (
        present > 1 ||
        view.getUint32(196, true) !== 0 ||
        (present === 1 && scrapes === 0) ||
        (present === 0 && (complete !== 0 || incomplete !== 0 || downloaded !== 0))
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const swarm: TrackerSwarm | null =
        present === 1 ? Object.freeze({ complete, downloaded, incomplete }) : null;
    return { scrape_failures: view.getUint32(176, true), scrapes, swarm };
}

export function decode_tracker(
    bytes: Uint8Array,
    view: DataView,
    transfer_error_len: number,
    layout: Readonly<{ header_bytes: number; trailing_bytes: number; scrape?: boolean }> = {
        header_bytes: 136,
        trailing_bytes: 0,
    }
): TrackerSnapshot {
    const enabled = view.getUint32(112, true);
    const phase = phases[view.getUint32(128, true)];
    const status = view.getUint32(124, true);
    const length = view.getUint32(132, true);
    if (
        enabled > 1 ||
        !phase ||
        (phase !== "disabled") !== (enabled === 1) ||
        length > 128 ||
        (length !== 0) !== (status !== 0)
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const start = layout.header_bytes + transfer_error_len;
    if (bytes.byteLength !== start + length + layout.trailing_bytes) {
        throw new Error("InvalidEngineLength");
    }
    return Object.freeze({
        announces: view.getUint32(116, true),
        enabled: enabled === 1,
        error:
            status === 0
                ? null
                : native_error(status, decoder.decode(bytes.subarray(start, start + length))),
        failures: view.getUint32(120, true),
        phase,
        ...decode_swarm(view, layout.scrape === true),
    });
}
