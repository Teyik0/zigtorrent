import { expect, test } from "bun:test";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { resolve_native_library } from "../src/native_path";
import { capture } from "../src/result";

const elf = new Uint8Array([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0]);
const mach_o = new Uint8Array([0xcf, 0xfa, 0xed, 0xfe, 7, 0, 0, 1]);

async function with_native_directory(
    operation: (root: string, directory: URL) => Promise<void>
): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), "zt-native-"));
    try {
        await operation(root, pathToFileURL(`${root}/`));
    } finally {
        await rm(root, { force: true, recursive: true });
    }
}

test("native loader prefers the platform-arch artifact over the legacy path", async () => {
    await with_native_directory(async (root, directory) => {
        await mkdir(join(root, "linux-x64"));
        await writeFile(join(root, "linux-x64", "zigtorrent.node"), elf);
        await writeFile(join(root, "zigtorrent.node"), elf);
        const host = { arch: "x64", directory, platform: "linux" };
        expect(resolve_native_library(undefined, host)).toBe(
            join(root, "linux-x64", "zigtorrent.node")
        );
    });
});

test("native loader falls back to a legacy artifact built for the same OS", async () => {
    await with_native_directory(async (root, directory) => {
        await writeFile(join(root, "zigtorrent.node"), mach_o);
        const host = { arch: "arm64", directory, platform: "darwin" };
        expect(resolve_native_library(undefined, host)).toBe(join(root, "zigtorrent.node"));
    });
});

test("native loader rejects a legacy artifact built for another OS", async () => {
    await with_native_directory(async (root, directory) => {
        await writeFile(join(root, "zigtorrent.node"), mach_o);
        const host = { arch: "x64", directory, platform: "win32" };
        const result = capture(() => resolve_native_library(undefined, host));
        expect(result.error?.code).toBe("InvalidNativeAddon");
        expect(result.error?.message).toContain("win32-x64");
    });
});

test("native loader keeps explicit paths and URLs untouched", () => {
    expect(resolve_native_library("/explicit/zigtorrent.node")).toBe("/explicit/zigtorrent.node");
    const windows = process.platform === "win32";
    const url = windows
        ? "file:///C:/explicit/zigtorrent.node"
        : "file:///explicit/zigtorrent.node";
    const path = windows ? "C:\\explicit\\zigtorrent.node" : "/explicit/zigtorrent.node";
    expect(resolve_native_library(new URL(url))).toBe(path);
});
