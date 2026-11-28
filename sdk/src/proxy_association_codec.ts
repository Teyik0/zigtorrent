import { error_codes } from "./error_codes";
import type { ErrorCode } from "./result";
import type { ProxyAssociationSnapshot, ProxyAssociationState } from "./types";

const states: readonly ProxyAssociationState[] = ["none", "up", "retrying"];

export function proxy_association_state(value: number): ProxyAssociationState | undefined {
    return states[value];
}

export function proxy_error_name(status: number): ErrorCode | null | undefined {
    if (status === 0) {
        return null;
    }
    return error_codes[status - 1];
}

export function decode_proxy_association(
    view: DataView,
    offset: number
): ProxyAssociationSnapshot | null {
    const proxy_association = proxy_association_state(view.getUint32(offset, true));
    const proxy_last_error = proxy_error_name(view.getUint32(offset + 4, true));
    if (proxy_association === undefined || proxy_last_error === undefined) {
        return null;
    }
    return Object.freeze({
        proxy_association,
        proxy_last_error,
        proxy_retries: view.getUint32(offset + 8, true),
    });
}
