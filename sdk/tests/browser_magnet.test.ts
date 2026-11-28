import { expect, test } from "bun:test";
import { BrowserCore } from "../src/wasm/browser_abi";
import type { WebTorrentMagnetDownloadOptions } from "../src/wasm/browser_types";
import { create_webtorrent_magnet_download } from "../src/wasm/webtorrent_magnet";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const binary = await Bun.file(wasm_path).arrayBuffer();
const hash = "0123456789abcdef0123456789abcdef01234567";
const magnet = `magnet:?xt=urn:btih:${hash}`;
const source = (value: string) => new TextEncoder().encode(value);

test("browser magnet core owns identity and does not expose an unauthenticated catalogue", async () => {
    const peer = new Uint8Array(20).fill(0x35);
    const core = await BrowserCore.create_magnet(binary, source(magnet), peer, 1000);
    expect(core.info_hash()).toBe(hash);
    expect(() => core.metadata()).toThrow("MetadataNotReady");
    expect(core.exports.zt_browser_source_len()).toBe(0);
    expect(core.exports.zt_browser_total_bytes()).toBe(0n);
    const frame = core.view(
        core.exports.zt_browser_output_ptr(),
        core.exports.zt_browser_output_len()
    );
    expect(frame.byteLength).toBe(68);
    expect(frame[25]).toBe(0x10);
    expect(frame.subarray(48)).toEqual(peer);
    core.exports.zt_browser_cancel();
    core.exports.zt_browser_ack_output(0, core.now());
});

test("browser magnet core admits BEP 53 so= selections before metadata", async () => {
    const peer = new Uint8Array(20).fill(0x36);
    const core = await BrowserCore.create_magnet(binary, source(`${magnet}&so=0,2-3`), peer, 1000);
    expect(core.info_hash()).toBe(hash);
    expect(() => core.metadata()).toThrow("MetadataNotReady");
    core.exports.zt_browser_cancel();
    core.exports.zt_browser_ack_output(0, core.now());
});

test("browser magnet rejects unsupported required sources and formats before browser networking", async () => {
    let storage_calls = 0;
    const create_storage = () => {
        storage_calls += 1;
        return Promise.reject(new Error("StorageMustNotBeCreated"));
    };
    const cases = [
        ["not-a-magnet", "InvalidScheme"],
        ["magnet:?dn=only", "MissingExactTopic"],
        [`${magnet}&so=64`, "InvalidFileIndex"],
        [`${magnet}&so=`, "InvalidParameter"],
        [`${magnet}&x.pe=127.0.0.1:1`, "UnsupportedMagnetParameter"],
        [`${magnet}&ws=https%3A%2F%2Fexample.invalid`, "UnsupportedMagnetParameter"],
        [`${magnet}&xt=urn:btmh:1220${"00".repeat(32)}`, "UnsupportedFormat"],
    ] as const;
    for (const [value, code] of cases) {
        const result = await create_webtorrent_magnet_download(binary, {
            create_storage,
            magnet: value,
            tracker_url: "ws://127.0.0.1:1",
        });
        expect(result.error?.code).toBe(code);
    }
    expect(storage_calls).toBe(0);
});

test("browser magnet captures cancellation and bounded input before initialization", async () => {
    let storage_calls = 0;
    const controller = new AbortController();
    controller.abort();
    const options: WebTorrentMagnetDownloadOptions = {
        create_storage: () => {
            storage_calls += 1;
            return Promise.reject(new Error("StorageMustNotBeCreated"));
        },
        magnet,
        signal: controller.signal,
        tracker_url: "ws://127.0.0.1:1",
    };
    expect((await create_webtorrent_magnet_download(binary, options)).error?.code).toBe("Canceled");
    const oversized = { ...options, magnet: "é".repeat(65_536), signal: undefined };
    expect((await create_webtorrent_magnet_download(binary, oversized)).error?.code).toBe(
        "InputTooLarge"
    );
    const invalid = { ...options, signal: {} } as unknown as WebTorrentMagnetDownloadOptions;
    expect((await create_webtorrent_magnet_download(binary, invalid)).error?.code).toBe(
        "InvalidAbortSignal"
    );
    expect(storage_calls).toBe(0);
});
