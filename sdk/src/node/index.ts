import { createRequire } from "node:module";
import { validate_bytes, validate_source } from "../codec";
import type { EngineCommand } from "../engine_codec";
import { encode_command, engine_request_bytes_max } from "../engine_codec";
import { decode_inspected_metadata } from "../inspector_codec";
import { resolve_native_library } from "../native_path";
import { create_native_engine_with, type NativeEngine } from "../native_trust";
import type { Result } from "../result";
import { capture, capture_async, native_error } from "../result";
import type { EngineCapacity, InspectedTorrentMetadata, Inspector } from "../types";

export function create_native_inspector(addon_path?: string): Result<Inspector> {
    return capture(() => {
        const addon: unknown = createRequire(import.meta.url)(resolve_native_library(addon_path));
        if (
            typeof addon !== "object" ||
            addon === null ||
            !("inspect" in addon) ||
            typeof addon.inspect !== "function"
        ) {
            throw new Error("InvalidNativeAddon");
        }
        const { inspect } = addon;
        return Object.freeze({
            inspect(source: Uint8Array): Result<InspectedTorrentMetadata> {
                return capture(() => {
                    validate_source(source);
                    const encoded: unknown = inspect(source);
                    if (!(encoded instanceof Uint8Array)) {
                        throw new Error("InvalidNativeResult");
                    }
                    return decode_inspected_metadata(source, encoded);
                });
            },
        });
    });
}

const request_id_max = 0xff_ff_ff_fe;
const close_request_id = 0xff_ff_ff_ff;

type Completion = (id: number, status: number, message: string, bytes: Uint8Array) => void;
type Addon = {
    engine_open(callback: Completion): number;
    engine_submit(source: Uint8Array, id: number): void;
};
type Pending = {
    resolve(bytes: Uint8Array): void;
    reject(cause: unknown): void;
};

function load_engine(addon_path: string): Addon {
    const addon: unknown = createRequire(import.meta.url)(addon_path);
    if (
        typeof addon !== "object" ||
        addon === null ||
        !("engine_open" in addon) ||
        typeof addon.engine_open !== "function" ||
        !("engine_submit" in addon) ||
        typeof addon.engine_submit !== "function"
    ) {
        throw new Error("InvalidNativeAddon");
    }
    return addon as Addon;
}

function transport(addon: Addon): EngineCommand {
    const pending = new Map<number, Pending>();
    const waiting: (() => void)[] = [];
    let next_id = 1;
    let capacity = 0;
    const take_id = (): number => {
        let id = next_id;
        while (pending.has(id)) {
            id = id >= request_id_max ? 1 : id + 1;
        }
        next_id = id >= request_id_max ? 1 : id + 1;
        return id;
    };
    const wake = () => {
        if (pending.size < capacity - 1) {
            waiting.shift()?.();
        }
    };
    capacity = addon.engine_open((id, status, message, bytes) => {
        const request = pending.get(id);
        if (!request) {
            return;
        }
        pending.delete(id);
        wake();
        const result = capture(() => {
            if (status !== 0) {
                throw native_error(status, message);
            }
            if (!(bytes instanceof Uint8Array)) {
                throw new Error("InvalidNativeResult");
            }
            return bytes;
        });
        if (result.error === null) {
            request.resolve(result.data);
        } else {
            request.reject(result.error);
        }
    });
    return async (source, decode) => {
        validate_bytes(source, engine_request_bytes_max);
        const closes =
            source.byteLength >= 8 &&
            new DataView(source.buffer, source.byteOffset, source.byteLength).getUint32(4, true) ===
                6;
        if (closes && pending.size >= capacity) {
            throw new Error("QueueFull");
        }
        if (!closes && (waiting.length > 0 || pending.size >= capacity - 1)) {
            await new Promise<void>((resume) => waiting.push(resume));
            while (pending.size >= capacity - 1) {
                await new Promise<void>((resume) => waiting.unshift(resume));
            }
        }
        const id = closes ? close_request_id : take_id();
        const bytes = await new Promise<Uint8Array>((resolve, reject) => {
            pending.set(id, { reject, resolve });
            try {
                addon.engine_submit(source, id);
            } catch (cause) {
                pending.delete(id);
                reject(cause);
                wake();
            }
        });
        return decode(bytes);
    };
}

export function create_native_engine(
    addon_path?: string,
    capacity?: number | EngineCapacity
): Promise<Result<NativeEngine>> {
    return capture_async(async () => {
        const command = transport(load_engine(resolve_native_library(addon_path)));
        try {
            return await create_native_engine_with(command, capacity);
        } catch (cause) {
            await Promise.resolve(command(encode_command(6), () => undefined)).catch(
                () => undefined
            );
            throw cause;
        }
    });
}

export type { NativeEngine, NativeTlsTrust } from "../native_trust";
export type {
    AvailabilitySnapshot,
    CheckQueuePosition,
    ChokingOptions,
    CreateTorrentOptions,
    DhtGetItemOptions,
    DhtItem,
    DhtItemSigning,
    DhtListenerOptions,
    DhtListenerSnapshot,
    DhtPutItemOptions,
    DhtPutResult,
    DhtRequestOptions,
    DhtSampleOptions,
    DhtSamples,
    DhtScrapeEstimate,
    DhtScrapeOptions,
    EncryptionLevel,
    EncryptionPolicy,
    FilePathMapping,
    IpFilterRule,
    IpFilterSnapshot,
    NatPmpMapping,
    NatPmpOptions,
    NatPmpSnapshot,
    PeerClassInfo,
    PeerClassName,
    PeerClassOptions,
    PortFilterRule,
    PortMappingEntry,
    PortMappingOptions,
    PortMappingPhase,
    PortMappingProviderStatus,
    PortMappingSnapshot,
    PortMappingStrategy,
    ProxyType,
    RateLimits,
    SessionSettings,
    SwarmOptions,
    TcpListenerOptions,
    TcpListenerSnapshot,
    TrackerOptions,
    WebseedSource,
} from "../types";
