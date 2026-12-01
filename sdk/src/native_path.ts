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

type NativeFiles = Readonly<{
    exists(path: string): boolean;
    header(path: string): Uint8Array;
    path(url: URL): string;
}>;

const header_bytes = 4;

function bun_files(): NativeFiles {
    return {
        exists: (path) => Bun.file(path).size > 0,
        header: (path) => Bun.mmap(path).slice(0, header_bytes),
        path: (url) => Bun.fileURLToPath(url),
    };
}

function node_files(): NativeFiles {
    const fs = process.getBuiltinModule("node:fs");
    const url_module = process.getBuiltinModule("node:url");
    return {
        exists: (path) => fs.existsSync(path),
        header(path) {
            const header = new Uint8Array(header_bytes);
            const descriptor = fs.openSync(path, "r");
            try {
                const length = fs.readSync(descriptor, header, 0, header.length, 0);
                return header.subarray(0, length);
            } finally {
                fs.closeSync(descriptor);
            }
        },
        path: (url) => url_module.fileURLToPath(url),
    };
}

function native_files(): NativeFiles {
    return typeof Bun === "undefined" ? node_files() : bun_files();
}

function binary_platform(files: NativeFiles, path: string): string | null {
    const header = files.header(path);
    if (header.length !== header_bytes) {
        return null;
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
    if (requested !== undefined && !(requested instanceof URL)) {
        return requested;
    }
    const files = native_files();
    if (requested !== undefined) {
        return files.path(requested);
    }
    const platform_path = files.path(
        new URL(`${native_platform_key(host)}/${library_name}`, host.directory)
    );
    if (files.exists(platform_path)) {
        return platform_path;
    }
    const legacy_path = files.path(new URL(library_name, host.directory));
    if (files.exists(legacy_path) && binary_platform(files, legacy_path) === host.platform) {
        return legacy_path;
    }
    throw unavailable(host, [platform_path, legacy_path]);
}
