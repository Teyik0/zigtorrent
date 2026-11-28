import { closeSync, existsSync, openSync, readSync } from "node:fs";
import { fileURLToPath } from "node:url";

export type NativeHost = Readonly<{ platform: string; arch: string; directory: URL }>;

const library_name = "zigtorrent.node";
const default_host: NativeHost = Object.freeze({
    arch: process.arch,
    directory: new URL("../native/", import.meta.url),
    platform: process.platform,
});

export function native_platform_key(host: NativeHost = default_host): string {
    return `${host.platform}-${host.arch}`;
}

function binary_platform(path: string): string | null {
    const header = new Uint8Array(4);
    const descriptor = openSync(path, "r");
    try {
        if (readSync(descriptor, header, 0, header.length, 0) !== header.length) {
            return null;
        }
    } finally {
        closeSync(descriptor);
    }
    const [first, second, third, fourth] = header;
    if (first === 0x7f && second === 0x45 && third === 0x4c && fourth === 0x46) {
        return "linux";
    }
    if (first === 0x4d && second === 0x5a) {
        return "win32";
    }
    if (first === 0xcf && second === 0xfa && third === 0xed && fourth === 0xfe) {
        return "darwin";
    }
    return null;
}

function unavailable(host: NativeHost, candidates: readonly string[]): Error {
    const key = native_platform_key(host);
    const message =
        `InvalidNativeAddon: no zigtorrent native addon for ${key}; ` +
        `looked for ${candidates.join(" and ")}`;
    return Object.assign(new Error(message), {
        cause: Object.freeze({ candidates, platform: key }),
        code: "InvalidNativeAddon",
    });
}

export function resolve_native_library(
    requested?: string | URL,
    host: NativeHost = default_host
): string {
    if (requested !== undefined) {
        return requested instanceof URL ? fileURLToPath(requested) : requested;
    }
    const platform_path = fileURLToPath(
        new URL(`${native_platform_key(host)}/${library_name}`, host.directory)
    );
    if (existsSync(platform_path)) {
        return platform_path;
    }
    const legacy_path = fileURLToPath(new URL(library_name, host.directory));
    if (existsSync(legacy_path) && binary_platform(legacy_path) === host.platform) {
        return legacy_path;
    }
    throw unavailable(host, [platform_path, legacy_path]);
}
