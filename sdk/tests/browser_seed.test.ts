import { expect, test } from "bun:test";
import { BrowserSeedCore } from "../src/wasm/browser_seed_abi";
import { BrowserResponderCodec } from "../src/wasm/responder_codec";
import { create_webtorrent_seed } from "../src/wasm/webtorrent_seed";
import { fixture } from "./browser_fixture";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const binary = await Bun.file(wasm_path).arrayBuffer();
const manifest = fixture() as { source: string; torrent: string; info_hash: string; total: number };
const payload = Uint8Array.from(Buffer.from(manifest.source, "base64"));
const torrent = Uint8Array.from(Buffer.from(manifest.torrent, "base64"));
const peer = new Uint8Array(20).fill(0x35);
const text = (bytes: Uint8Array): string =>
    Array.from(bytes, (value) => String.fromCharCode(value)).join("");
const hash = text(Uint8Array.from(Buffer.from(manifest.info_hash, "hex")));

test("browser seeder verifies every piece before readiness and reuses bounded read storage", async () => {
    const core = await BrowserSeedCore.create(binary, torrent, peer, 5000);
    expect(core.metadata().info_hash).toBe(manifest.info_hash);
    for (let index = 0; index < 4; index += 1) {
        expect(core.exports.zt_seed_action()).toBe(1);
        const offset = Number(core.exports.zt_seed_read_offset());
        const bytes = core.view(core.exports.zt_seed_read_ptr(), core.exports.zt_seed_read_len());
        bytes.set(payload.subarray(offset, offset + bytes.byteLength));
        core.check(core.exports.zt_seed_ack_read(1, core.now()));
    }
    expect(core.exports.zt_seed_action()).toBe(3);
    expect(core.exports.zt_seed_verified_bytes()).toBe(BigInt(manifest.total));
    expect(core.exports.zt_seed_uploaded_bytes()).toBe(0n);
    core.exports.zt_seed_cancel();
});

test("browser seeder cancellation hides new pointers but retains an outstanding mutable view", async () => {
    const core = await BrowserSeedCore.create(binary, torrent, peer, 5000);
    const bytes = core.view(core.exports.zt_seed_read_ptr(), core.exports.zt_seed_read_len());
    bytes.fill(0x5a);
    const snapshot = Uint8Array.from(bytes);
    core.exports.zt_seed_cancel();
    expect(core.exports.zt_seed_read_ptr()).toBe(0);
    expect(core.exports.zt_seed_read_len()).toBe(0);
    expect(core.exports.zt_seed_init(torrent.byteLength, 5000, core.now())).toBe(2);
    expect(bytes).toEqual(snapshot);
    expect(core.exports.zt_seed_ack_read(0, core.now())).toBe(1);
    expect(core.exports.zt_seed_uploaded_bytes()).toBe(0n);
});

test("browser seed signaling retains the first offer identity across refresh and hostile replacements", async () => {
    const core = await BrowserSeedCore.create(binary, torrent, peer, 5000);
    const codec = new BrowserResponderCodec(core, manifest.info_hash, peer);
    const started = JSON.parse(codec.status("started", { uploaded_bytes: 0n }));
    expect(started.left).toBe(0);
    expect(started.downloaded).toBe(0);
    expect(started.offers).toEqual([]);
    const offer = (remote: string, id: string) =>
        JSON.stringify({
            action: "announce",
            info_hash: hash,
            offer: { sdp: "v=0\r\n", type: "offer" },
            offer_id: id,
            peer_id: remote,
        });
    expect(codec.reply(offer(text(peer), "a".repeat(20))).kind).toBe("ignored");
    expect(codec.reply(offer("p".repeat(20), "o".repeat(20))).kind).toBe("offer");
    codec.reply(JSON.stringify({ action: "announce", info_hash: hash, interval: 1 }));
    expect(codec.reply(offer("q".repeat(20), "x".repeat(20))).kind).toBe("ignored");
    const answer = JSON.parse(codec.answer("v=0\r\n", { uploaded_bytes: 7n }));
    expect(answer.to_peer_id).toBe("p".repeat(20));
    expect(answer.offer_id).toBe("o".repeat(20));
    expect(answer.uploaded).toBe(7);
    expect(answer.left).toBe(0);
    core.exports.zt_seed_cancel();
    core.exports.zt_seed_ack_read(0, core.now());
});

test("browser seed rejects private metadata before reading application storage or opening networking", async () => {
    let reads = 0;
    const result = await create_webtorrent_seed(binary, {
        storage: {
            read: () => {
                reads += 1;
                return Promise.resolve();
            },
        },
        torrent: new TextEncoder().encode(
            "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:7:privatei1eee"
        ),
        tracker_url: "ws://127.0.0.1:1",
    });
    expect(result.error?.code).toBe("PrivateTorrentUnsupported");
    expect(reads).toBe(0);
});
