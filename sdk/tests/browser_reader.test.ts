import { expect, test } from "bun:test";
import { create_wasm_verified_reader } from "../src/wasm/browser_reader";
import { fixture } from "./browser_fixture";

const wasm_path =
    process.argv.find((value) => value.startsWith("--wasm="))?.slice(7) ??
    process.env.ZIGTORRENT_WASM ??
    new URL("../../zig-out/lib/zigtorrent.wasm", import.meta.url);
const binary = await Bun.file(wasm_path).arrayBuffer();
const manifest = fixture() as { source: string; torrent: string };
const torrent = Uint8Array.from(Buffer.from(manifest.torrent, "base64"));
const source = Uint8Array.from(Buffer.from(manifest.source, "base64"));

function options() {
    const reads: bigint[] = [];
    return {
        reads,
        storage: {
            read(offset: bigint, destination: Uint8Array<ArrayBuffer>) {
                reads.push(offset);
                destination.set(
                    source.subarray(Number(offset), Number(offset) + destination.length)
                );
                return Promise.resolve();
            },
        },
        torrent,
    };
}

test("browser verified reader reads exact cross-piece ranges without startup storage or network", async () => {
    const request = options();
    const result = await create_wasm_verified_reader(binary, request);
    expect(result.error).toBeNull();
    if (result.error) {
        return;
    }
    expect(request.reads).toEqual([]);
    const destination = new Uint8Array(40_000);
    expect((await result.data.read(30_000n, destination)).error).toBeNull();
    expect(destination).toEqual(source.subarray(30_000, 70_000));
    expect(request.reads).toEqual([0n, 32_768n, 65_536n]);
    expect((await result.data.close()).error).toBeNull();
    expect((await result.data.close()).error).toBeNull();
    expect((await result.data.read(0n, new Uint8Array(1))).error?.code).toBe("Canceled");
});

test("browser verified reader rehashes storage on every read and never exposes corrupt piece bytes", async () => {
    const request = options();
    const state = new Set<string>();
    const { read } = request.storage;
    request.storage.read = async (offset, destination) => {
        await read(offset, destination);
        if (state.has("corrupt")) {
            destination[0] = ((destination[0] ?? 0) + 1) % 256;
        }
    };
    const result = await create_wasm_verified_reader(binary, request);
    if (result.error) {
        throw result.error;
    }
    const destination = new Uint8Array(8);
    expect((await result.data.read(0n, destination)).error).toBeNull();
    state.add("corrupt");
    destination.fill(0x5a);
    expect((await result.data.read(0n, destination)).error?.code).toBe("HashMismatch");
    expect(destination).toEqual(new Uint8Array(8).fill(0x5a));
    await result.data.close();
});

test("browser verified reader rejects invalid ranges and shared buffers before storage", async () => {
    const request = options();
    const result = await create_wasm_verified_reader(binary, request);
    if (result.error) {
        throw result.error;
    }
    expect((await result.data.read(-1n, new Uint8Array(1))).error?.message).toBe(
        "InvalidReadRange"
    );
    expect((await result.data.read(BigInt(source.length), new Uint8Array(1))).error?.message).toBe(
        "InvalidReadRange"
    );
    expect(
        (
            await result.data.read(
                0n,
                new Uint8Array(new SharedArrayBuffer(1)) as unknown as Uint8Array<ArrayBuffer>
            )
        ).error?.message
    ).toBe("ExpectedUnsharedUint8Array");
    expect((await result.data.read(BigInt(source.length), new Uint8Array(0))).error).toBeNull();
    expect(request.reads).toEqual([]);
    await result.data.close();
});

test("browser verified reader cancellation settles while preserving a suspended storage borrow", async () => {
    const entered = Promise.withResolvers<Uint8Array<ArrayBuffer>>();
    const released = Promise.withResolvers<void>();
    const returned = Promise.withResolvers<void>();
    const result = await create_wasm_verified_reader(binary, {
        storage: {
            async read(_offset, destination) {
                destination.fill(0x5a);
                entered.resolve(destination);
                await released.promise;
                expect(destination).toEqual(new Uint8Array(destination.length).fill(0x5a));
                returned.resolve();
            },
        },
        torrent,
    });
    if (result.error) {
        throw result.error;
    }
    const destination = new Uint8Array(8).fill(0x66);
    const pending = result.data.read(0n, destination);
    await entered.promise;
    expect((await result.data.read(0n, new Uint8Array(1))).error?.code).toBe("EngineBusy");
    await result.data.close();
    expect((await pending).error?.code).toBe("Canceled");
    released.resolve();
    await returned.promise;
    await Bun.sleep(0);
    expect(destination).toEqual(new Uint8Array(8).fill(0x66));
});

test("browser verified reader timeout settles without overwriting a late storage borrow", async () => {
    const entered = Promise.withResolvers<Uint8Array<ArrayBuffer>>();
    const release = Promise.withResolvers<void>();
    const result = await create_wasm_verified_reader(binary, {
        storage: {
            async read(_offset, destination) {
                destination.fill(0x5a);
                entered.resolve(destination);
                await release.promise;
                expect(destination.every((byte) => byte === 0x5a)).toBe(true);
            },
        },
        timeout_ms: 20,
        torrent,
    });
    if (result.error) {
        throw result.error;
    }
    const destination = new Uint8Array(1).fill(0x66);
    const pending = result.data.read(0n, destination);
    await entered.promise;
    expect((await pending).error?.code).toBe("Timeout");
    expect(destination[0]).toBe(0x66);
    release.resolve();
    await Bun.sleep(0);
    expect((await result.data.read(0n, destination)).error?.code).toBe("Timeout");
    await result.data.close();
});

test("browser verified reader preserves original storage failures without copying bytes", async () => {
    const failure = new Error("InjectedStorageRead");
    const result = await create_wasm_verified_reader(binary, {
        storage: { read: () => Promise.reject(failure) },
        torrent,
    });
    if (result.error) {
        throw result.error;
    }
    const destination = new Uint8Array(1).fill(0x66);
    expect((await result.data.read(0n, destination)).error?.cause).toBe(failure);
    expect(destination[0]).toBe(0x66);
    await result.data.close();
});

test("browser verified reader keeps only verified prefix if a later piece is corrupt", async () => {
    const request = options();
    const { read } = request.storage;
    request.storage.read = async (offset, destination) => {
        await read(offset, destination);
        if (offset === 32_768n) {
            destination[0] = ((destination[0] ?? 0) + 1) % 256;
        }
    };
    const result = await create_wasm_verified_reader(binary, request);
    if (result.error) {
        throw result.error;
    }
    const destination = new Uint8Array(40_000).fill(0x5a);
    expect((await result.data.read(30_000n, destination)).error?.code).toBe("HashMismatch");
    expect(destination.subarray(0, 2768)).toEqual(source.subarray(30_000, 32_768));
    expect(destination.subarray(2768).every((byte) => byte === 0x5a)).toBe(true);
    await result.data.close();
});
