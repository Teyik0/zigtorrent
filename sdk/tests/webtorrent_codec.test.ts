import { expect, test } from "bun:test";
import { BrowserCore } from "../src/wasm/browser_abi";
import { BrowserTrackerCodec } from "../src/wasm/tracker_codec";
import { create_webtorrent_download } from "../src/wasm/webtorrent_download";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const source = new TextEncoder().encode(
    "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:ee"
);
const peer_id = new Uint8Array(20).fill(0x35);
const offer_id = Uint8Array.from({ length: 20 }, (_, index) => 0xe0 + index);
const remote_id = new Uint8Array(20).fill(0x51);
const core = await BrowserCore.create(
    await Bun.file(wasm_path).arrayBuffer(),
    source,
    peer_id,
    5000
);
const metadata = core.metadata();
const codec = new BrowserTrackerCodec(core, metadata.info_hash, peer_id, offer_id, 99_019n);
const binary = (bytes: Uint8Array): string =>
    Array.from(bytes, (byte) => String.fromCharCode(byte)).join("");
const hash = binary(Uint8Array.from(Buffer.from(metadata.info_hash, "hex")));

function answer(changes: Record<string, unknown> = {}): string {
    return JSON.stringify({
        action: "announce",
        answer: { sdp: "v=0\r\na=é😀\r\n", type: "answer" },
        info_hash: hash,
        offer_id: binary(offer_id),
        peer_id: binary(remote_id),
        ...changes,
    });
}

test("WebTorrent WASM codec preserves binary identities Unicode and exact lifecycle counters", () => {
    const request = JSON.parse(codec.announce("v=0\r\na=é😀\r\n"));
    expect(request.action).toBe("announce");
    expect(request.info_hash).toBe(hash);
    expect(request.peer_id).toBe(binary(peer_id));
    expect(request.left).toBe(99_019);
    expect(request.numwant).toBe(1);
    expect(request.offers).toEqual([
        { offer: { sdp: "v=0\r\na=é😀\r\n", type: "offer" }, offer_id: binary(offer_id) },
    ]);
    const completed = JSON.parse(
        codec.status("completed", { downloaded_bytes: 99_019n, left_bytes: 0n })
    );
    expect(completed.event).toBe("completed");
    expect(completed.downloaded).toBe(99_019);
    expect(completed.left).toBe(0);
    expect(completed.offers).toBeUndefined();
    const update = JSON.parse(
        codec.status("update", { downloaded_bytes: 3n, left_bytes: 99_016n })
    );
    expect(update.event).toBeUndefined();
    expect(update.offers).toEqual([]);
});

test("WebTorrent WASM codec owns replies and ignores wrong swarm self and stale offers", () => {
    const accepted = codec.reply(answer());
    expect(accepted).toEqual({ kind: "answer", sdp: "v=0\r\na=é😀\r\n" });
    expect(Object.isFrozen(accepted)).toBe(true);
    expect(codec.reply(answer({ info_hash: "z".repeat(20) }))).toEqual({ kind: "ignored" });
    expect(codec.reply(answer({ peer_id: binary(peer_id) }))).toEqual({ kind: "ignored" });
    expect(codec.reply(answer({ offer_id: "z".repeat(20) }))).toEqual({ kind: "ignored" });
    expect(
        codec.reply(JSON.stringify({ action: "announce", info_hash: hash, interval: 1 }))
    ).toEqual({
        interval_ms: 1000,
        kind: "update",
    });
    expect(codec.reply(JSON.stringify({ action: "announce", "failure reason": "denied" }))).toEqual(
        {
            kind: "failure",
            reason: "denied",
        }
    );
    expect(accepted).toEqual({ kind: "answer", sdp: "v=0\r\na=é😀\r\n" });
});

test("WebTorrent WASM codec rejects malformed Unicode quotas and unsafe numeric conversion", () => {
    expect(() => codec.reply(answer().slice(0, -1))).toThrow("InvalidJson");
    expect(() => codec.reply("\ud800")).toThrow("InvalidJson");
    expect(() => codec.announce("é".repeat(32_768))).toThrow("InputTooLarge");
    expect(() => codec.reply(" ".repeat(65_537))).toThrow("InputTooLarge");
    expect(() =>
        codec.reply(JSON.stringify({ action: "announce", info_hash: hash, interval: 0 }))
    ).toThrow("InvalidTrackerInterval");
    for (const count of [-1n, 9_007_199_254_740_992n]) {
        expect(() => codec.status("stopped", { downloaded_bytes: count, left_bytes: 0n })).toThrow(
            "TrackerCounterTooLarge"
        );
    }
    const valid = codec.reply(answer());
    expect(valid.kind).toBe("answer");
});

test("WebTorrent factory rejects private metainfo before creating browser network resources", async () => {
    const private_source = new TextEncoder().encode(
        "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:7:privatei1eee"
    );
    const result = await create_webtorrent_download(await Bun.file(wasm_path).arrayBuffer(), {
        storage: { flush: () => Promise.resolve(), write: () => Promise.resolve() },
        torrent: private_source,
        tracker_url: "ws://127.0.0.1:1",
    });
    expect(result.error?.code).toBe("PrivateTorrentUnsupported");
});

test("WebTorrent unknown length is omitted without rounding or announcing a false seed", () => {
    const unknown = new BrowserTrackerCodec(core, metadata.info_hash, peer_id, offer_id, null);
    expect(JSON.parse(unknown.announce("v=0\r\n"))).not.toHaveProperty("left");
    const counters = { downloaded_bytes: 0n, left_bytes: null };
    expect(JSON.parse(unknown.status("update", counters))).not.toHaveProperty("left");
    expect(JSON.parse(unknown.status("stopped", counters))).not.toHaveProperty("left");
    expect(() => unknown.status("completed", counters)).toThrow("InvalidTrackerStatus");
});
