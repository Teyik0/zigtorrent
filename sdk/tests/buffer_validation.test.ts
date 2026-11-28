import { expect, test } from "bun:test";
import { validate_bytes, validate_source } from "../src/codec.ts";

test("buffer validation rejects shared storage hidden behind an own buffer getter", () => {
    const source = new Uint8Array(new SharedArrayBuffer(8));
    Object.defineProperty(source, "buffer", { get: () => new ArrayBuffer(8) });
    expect(() => validate_bytes(source, 8)).toThrow("ExpectedUnsharedUint8Array");
});

test("buffer validation checks actual byte length despite an own byteLength getter", () => {
    const source = new Uint8Array(9);
    Object.defineProperty(source, "byteLength", { get: () => 0 });
    expect(() => validate_bytes(source, 8)).toThrow("InputTooLarge");
    const oversized = new Uint8Array(1024 * 1024 + 1);
    Object.defineProperty(oversized, "byteLength", { get: () => 1 });
    expect(() => validate_source(oversized)).toThrow("InputTooLarge");
});

test("buffer validation rejects detached storage with disguised buffer and subarray", () => {
    const source = new Uint8Array(8);
    structuredClone(source.buffer, { transfer: [source.buffer] });
    Object.defineProperties(source, {
        buffer: { get: () => new ArrayBuffer(8) },
        subarray: { value: () => new Uint8Array(0) },
    });
    expect(() => validate_bytes(source, 8)).toThrow("DetachedArrayBuffer");
});

test("buffer validation accepts real zero length and subviews without copying or invoking overrides", () => {
    const buffer = new ArrayBuffer(32);
    const source = new Uint8Array(buffer, 8, 4);
    source.set([1, 2, 3, 4]);
    const fail = (): never => {
        throw new Error("OverriddenPropertyRead");
    };
    Object.defineProperties(source, {
        buffer: { get: fail },
        byteLength: { get: fail },
        subarray: { get: fail },
    });
    expect(validate_bytes(source, 4)).toBeUndefined();
    expect(source[0]).toBe(1);
    const shared_view = new Uint8Array(buffer, 8, 4);
    shared_view[0] = 7;
    expect(source[0]).toBe(7);
    expect(validate_bytes(new Uint8Array(0), 0)).toBeUndefined();
    expect(validate_bytes(new Uint8Array(buffer, 32, 0), 0)).toBeUndefined();
    expect(() => validate_bytes(source, 3)).toThrow("InputTooLarge");
});

test("buffer validation rejects wrong typed array brands", () => {
    for (const source of [new DataView(new ArrayBuffer(4)), new Uint16Array(2), {}]) {
        expect(() => validate_bytes(source as Uint8Array, 4)).toThrow("ExpectedUnsharedUint8Array");
    }
});

test("buffer validation fallback uses intrinsic DataView without subarray species", async () => {
    const module_path = new URL("../src/codec.ts", import.meta.url).href;
    const script = `
        const descriptor = Object.getOwnPropertyDescriptor;
        Object.getOwnPropertyDescriptor = (target, key) =>
            target === ArrayBuffer.prototype && key === "detached" ? undefined : descriptor(target, key);
        const { validate_bytes } = await import(${JSON.stringify(module_path)});
        Object.getOwnPropertyDescriptor = descriptor;
        const source = new Uint8Array(8);
        structuredClone(source.buffer, { transfer: [source.buffer] });
        Object.defineProperty(source, "subarray", { value: () => new Uint8Array(0) });
        try {
            validate_bytes(source, 8);
            throw new Error("DetachedInputAccepted");
        } catch (error) {
            if (!(error instanceof TypeError) || error.message !== "DetachedArrayBuffer") throw error;
        }
        const valid = new Uint8Array(4);
        Object.defineProperty(valid, "subarray", { get() { throw new Error("SpeciesCalled"); } });
        validate_bytes(valid, 4);
    `;
    const child = Bun.spawn([process.execPath, "--eval", script], {
        stderr: "pipe",
        stdout: "ignore",
        timeout: 2000,
    });
    const stderr = new Response(child.stderr).text();
    expect(await child.exited).toBe(0);
    expect(await stderr).toBe("");
});
