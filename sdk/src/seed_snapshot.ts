import { ipv6_text_at } from "./codec";
import type { TransferSnapshot } from "./types";

type SeedFields = Pick<
    TransferSnapshot,
    | "mode"
    | "listening"
    | "uploaded_bytes"
    | "connections_accepted"
    | "peer_errors"
    | "active_connections"
    | "bound_address"
>;

export const legacy_seed_fields: SeedFields = Object.freeze({
    active_connections: 0,
    bound_address: null,
    connections_accepted: 0,
    listening: false,
    mode: "download",
    peer_errors: 0,
    uploaded_bytes: 0n,
});

function bound_address(bytes: Uint8Array, view: DataView, listening: boolean): string | null {
    const port = view.getUint32(84, true);
    const family = view.getUint32(88, true);
    const address = bytes.subarray(96, 112);
    if (!listening) {
        if (port !== 0 || family !== 0 || address.some((byte) => byte !== 0)) {
            throw new Error("InvalidEngineSnapshot");
        }
        return null;
    }
    if (port < 1 || port > 65_535 || (family !== 4 && family !== 6)) {
        throw new Error("InvalidEngineSnapshot");
    }
    if (family === 4) {
        if (address.subarray(4).some((byte) => byte !== 0)) {
            throw new Error("InvalidEngineSnapshot");
        }
        return `${address.subarray(0, 4).join(".")}:${port}`;
    }
    return `[${ipv6_text_at(view, 96)}]:${port}`;
}

const download_connections_max = 510;

export function decode_seed_fields(bytes: Uint8Array, view: DataView): SeedFields {
    const mode = view.getUint32(56, true);
    const listening = view.getUint32(60, true);
    const active_connections = view.getUint32(80, true);
    if (
        mode > 1 ||
        listening > 1 ||
        active_connections > (mode === 0 ? download_connections_max : 2) ||
        view.getUint32(92, true) !== 0
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    return {
        active_connections,
        bound_address: bound_address(bytes, view, listening === 1),
        connections_accepted: view.getUint32(72, true),
        listening: listening === 1,
        mode: mode === 1 ? "seed" : "download",
        peer_errors: view.getUint32(76, true),
        uploaded_bytes: view.getBigUint64(64, true),
    };
}
