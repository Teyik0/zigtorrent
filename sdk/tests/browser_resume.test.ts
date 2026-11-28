import { expect, test } from "bun:test";
import { BrowserCore } from "../src/wasm/browser_abi";
import { browser_source_options } from "../src/wasm/browser_options";
import { DeferredBrowserStorage } from "../src/wasm/browser_storage";
import { fixture } from "./browser_fixture";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const binary = await Bun.file(wasm_path).arrayBuffer();
const manifest = fixture() as { source: string; torrent: string; info_hash: string };
const source = Uint8Array.from(Buffer.from(manifest.source, "base64"));
const torrent = Uint8Array.from(Buffer.from(manifest.torrent, "base64"));

function feed(core: BrowserCore, bytes: Uint8Array): void {
    core.view(core.exports.zt_browser_input_ptr(), bytes.length).set(bytes);
    core.check(core.exports.zt_browser_feed(bytes.length, core.now()));
}

async function initialized(): Promise<BrowserCore> {
    const core = await BrowserCore.create(
        binary,
        torrent,
        new Uint8Array(20).fill(0x34),
        1000,
        true
    );
    core.check(core.exports.zt_browser_ack_output(1, core.now()));
    const hello = new Uint8Array(68);
    hello.set(new TextEncoder().encode("\x13BitTorrent protocol"));
    hello.set(Uint8Array.from(Buffer.from(manifest.info_hash, "hex")), 28);
    hello.fill(0x51, 48);
    feed(core, hello);
    core.check(core.exports.zt_browser_ack_output(1, core.now()));
    expect(core.exports.zt_browser_action()).toBe(7);
    return core;
}

test("browser resume checks all existing pieces without network bytes and waits for flush", async () => {
    const core = await initialized();
    const { exports } = core;
    let reads = 0;
    let flushes = 0;
    for (let turn = 0; turn < 16; turn += 1) {
        const action = exports.zt_browser_action();
        if (action === 7) {
            const offset = Number(exports.zt_browser_resume_offset());
            const destination = core.view(
                exports.zt_browser_resume_ptr(),
                exports.zt_browser_resume_len()
            );
            destination.set(source.subarray(offset, offset + destination.length));
            reads += 1;
            core.check(exports.zt_browser_ack_resume(1, core.now()));
        } else if (action === 1) {
            core.check(exports.zt_browser_ack_output(1, core.now()));
        } else if (action === 3) {
            expect(exports.zt_browser_resumed_bytes()).toBe(BigInt(source.length));
            flushes += 1;
            core.check(exports.zt_browser_ack_flush(1, core.now()));
        } else {
            expect(action).toBe(4);
            break;
        }
    }
    expect(reads).toBe(4);
    expect(flushes).toBe(1);
    expect(exports.zt_browser_received_bytes()).toBe(0n);
    expect(exports.zt_browser_written_bytes()).toBe(BigInt(source.length));
});

test.each([0, 1])(
    "browser resume missing or corrupt piece %i reserves network requests without credit",
    async (present) => {
        const core = await initialized();
        const { exports } = core;
        core.view(exports.zt_browser_resume_ptr(), exports.zt_browser_resume_len()).fill(0);
        core.check(exports.zt_browser_ack_resume(present, core.now()));
        expect(exports.zt_browser_action()).toBe(0);
        expect(exports.zt_browser_resumed_bytes()).toBe(0n);
        expect(exports.zt_browser_verified_bytes()).toBe(0n);
        feed(core, new Uint8Array([0, 0, 0, 2, 5, 240, 0, 0, 0, 1, 1]));
        expect(exports.zt_browser_action()).toBe(1);
        expect(exports.zt_browser_output_len()).toBe(34);
        const output = core.view(exports.zt_browser_output_ptr(), exports.zt_browser_output_len());
        expect(new DataView(output.buffer, output.byteOffset).getUint32(5)).toBe(0);
        exports.zt_browser_cancel();
    }
);

test("browser resume timeout preserves pending mutable destination until late acknowledgement", async () => {
    const core = await initialized();
    const { exports } = core;
    const borrowed = core.view(exports.zt_browser_resume_ptr(), exports.zt_browser_resume_len());
    borrowed.fill(0x5a);
    expect(() => core.check(exports.zt_browser_tick(core.now() + 2000n))).toThrow("Timeout");
    expect(borrowed.every((byte) => byte === 0x5a)).toBe(true);
    expect(() => core.check(exports.zt_browser_ack_resume(1, core.now() + 2000n))).toThrow(
        "Timeout"
    );
    expect(borrowed.every((byte) => byte === 0x5a)).toBe(true);
    expect(exports.zt_browser_resumed_bytes()).toBe(0n);
});

test("browser resume validates storage before networking and captures method ownership", async () => {
    const storage = {
        flush: () => Promise.resolve(),
        read_existing() {
            expect(this.value).toBe(7);
            return Promise.resolve(true);
        },
        value: 7,
        write: () => Promise.resolve(),
    };
    expect(() =>
        browser_source_options({
            resume_existing: true,
            storage: {
                flush: storage.flush,
                write: storage.write,
            },
            torrent,
        })
    ).toThrow(new TypeError("ResumeStorageRequired"));
    expect(() =>
        browser_source_options({ resume_existing: 1 as unknown as boolean, storage, torrent })
    ).toThrow(new TypeError("InvalidResumeOptions"));
    const captured = browser_source_options({ resume_existing: true, storage, torrent });
    storage.read_existing = () => Promise.resolve(false);
    expect(await captured.storage.read_existing?.(0n, new Uint8Array(1))).toBe(true);
});

test("browser magnet resume validates returned storage at metadata admission", async () => {
    const core = await BrowserCore.create(binary, torrent, new Uint8Array(20), 1000);
    const storage = new DeferredBrowserStorage(
        () =>
            Promise.resolve({
                flush: () => Promise.resolve(),
                write: () => Promise.resolve(),
            }),
        true
    );
    await expect(storage.prepare(core.metadata())).rejects.toThrow("ResumeStorageRequired");
    core.exports.zt_browser_cancel();
});
