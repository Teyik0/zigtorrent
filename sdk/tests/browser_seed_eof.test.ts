import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { BrowserSeedCore } from "../src/wasm/browser_seed_abi";
import { BrowserSeedDriver } from "../src/wasm/browser_seed_driver";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const binary = await Bun.file(wasm_path).arrayBuffer();
const payload = new TextEncoder().encode("abc");
const torrent = Uint8Array.from(
    Buffer.concat([
        Buffer.from("d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:"),
        createHash("sha1").update(payload).digest(),
        Buffer.from("ee"),
    ])
);

class Channel extends EventTarget {
    ordered = true;
    maxRetransmits = null;
    maxPacketLifeTime = null;
    readyState = "open";
    bufferedAmount = 0;
    bufferedAmountLowThreshold = 0;
    binaryType = "arraybuffer";
    readonly sent: Uint8Array[] = [];

    send(bytes: Uint8Array): void {
        this.sent.push(Uint8Array.from(bytes));
    }

    receive(bytes: Uint8Array): void {
        this.dispatchEvent(new MessageEvent("message", { data: Uint8Array.from(bytes).buffer }));
    }

    close(): void {
        if (this.readyState === "closed") {
            return;
        }
        this.readyState = "closed";
        this.dispatchEvent(new Event("close"));
    }
}

async function pending_read() {
    const core = await BrowserSeedCore.create(binary, torrent, new Uint8Array(20).fill(0x35), 5000);
    const entered = Promise.withResolvers<void>();
    const release = Promise.withResolvers<void>();
    const returned = Promise.withResolvers<void>();
    let reads = 0;
    let borrowed: Uint8Array | undefined;
    const driver = new BrowserSeedDriver(core, {
        storage: {
            read: async (_offset, destination) => {
                reads += 1;
                if (reads === 2) {
                    borrowed = destination;
                    entered.resolve();
                    await release.promise;
                }
                destination.set(payload);
                if (reads === 2) {
                    returned.resolve();
                }
            },
        },
        timeout_ms: 5000,
    });
    driver.start();
    expect((await driver.ready).error).toBeNull();
    const channel = new Channel();
    driver.attach(channel as unknown as RTCDataChannel);
    const [first] = channel.sent;
    expect(first).toBeDefined();
    const hello = Uint8Array.from(first ?? []);
    hello.fill(0x42, 48);
    channel.receive(hello);
    channel.receive(new Uint8Array([0, 0, 0, 1, 2]));
    channel.receive(new Uint8Array([0, 0, 0, 13, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3]));
    await entered.promise;
    return { borrowed, channel, core, driver, release, returned };
}

function cleanup_active(active: Awaited<ReturnType<typeof pending_read>> | undefined): void {
    active?.release.resolve();
    active?.driver.close();
}

async function eof_case(truncated: boolean): Promise<void> {
    const original = Object.getOwnPropertyDescriptor(globalThis, "RTCDataChannel");
    Object.defineProperty(globalThis, "RTCDataChannel", { configurable: true, value: Channel });
    let active: Awaited<ReturnType<typeof pending_read>> | undefined;
    try {
        active = await pending_read();
        const before = Uint8Array.from(active.borrowed ?? []);
        const bytes = truncated ? [0, 0] : [0, 0, 0, 0];
        active.channel.receive(new Uint8Array(bytes));
        active.channel.close();
        const result = await active.driver.completion;
        if (truncated) {
            expect(result.error?.code).toBe("TruncatedFrame");
        } else {
            expect(result.error).toBeNull();
            expect(result.data?.close_reason).toBe("peer_closed");
        }
        expect(active.borrowed).toEqual(before);
        active.release.resolve();
        await active.returned.promise;
        expect(active.core.exports.zt_seed_uploaded_bytes()).toBe(0n);
    } finally {
        cleanup_active(active);
        if (original) {
            Object.defineProperty(globalThis, "RTCDataChannel", original);
        } else {
            Reflect.deleteProperty(globalThis, "RTCDataChannel");
        }
    }
}

test("seeder EOF validates queued truncated input while preserving a pending read", () =>
    eof_case(true));
test("seeder EOF accepts complete queued frames without uploading after closure", () =>
    eof_case(false));
