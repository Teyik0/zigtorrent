import { expect, test } from "bun:test";
import { BrowserQueue, ingress_bytes_max, ingress_chunks_max } from "../src/wasm/browser_queue";

test("browser ingress preserves borrowed chunks across partial consumption and ring wrap", () => {
    const queue = new BrowserQueue();
    const source = new Uint8Array([1, 2, 3, 4]);
    queue.push(source.buffer);
    expect(queue.peek(2)?.buffer).toBe(source.buffer);
    expect(queue.peek(2)).toEqual(new Uint8Array([1, 2]));
    queue.consume(2);
    expect(queue.peek(8)).toEqual(new Uint8Array([3, 4]));
    queue.consume(2);
    for (let index = 0; index < ingress_chunks_max; index += 1) {
        queue.push(new Uint8Array([index]).buffer);
    }
    expect(() => queue.push(new ArrayBuffer(1))).toThrow("InputTooLarge");
    queue.consume(1);
    queue.push(new Uint8Array([99]).buffer);
    for (let index = 1; index < ingress_chunks_max; index += 1) {
        expect(queue.peek(1)?.[0]).toBe(index);
        queue.consume(1);
    }
    expect(queue.peek(1)?.[0]).toBe(99);
    queue.consume(1);
    expect(queue.peek(1)).toBeUndefined();
});

test("browser ingress enforces byte capacity after partial consumption and resets on clear", () => {
    const queue = new BrowserQueue();
    queue.push(new ArrayBuffer(ingress_bytes_max));
    expect(() => queue.push(new ArrayBuffer(1))).toThrow("InputTooLarge");
    queue.consume(65_536);
    queue.push(new ArrayBuffer(65_536));
    expect(() => queue.push(new ArrayBuffer(1))).toThrow("InputTooLarge");
    for (const invalid of [0, -1, 0.5, Number.NaN, ingress_bytes_max]) {
        expect(() => queue.consume(invalid)).toThrow("InvalidEngineRequest");
    }
    expect(queue.peek(ingress_bytes_max)?.byteLength).toBe(ingress_bytes_max - 65_536);
    queue.clear();
    expect(queue.peek(1)).toBeUndefined();
    queue.push(new ArrayBuffer(ingress_bytes_max));
    queue.consume(ingress_bytes_max);
    expect(queue.peek(1)).toBeUndefined();
});

test("browser ingress rejects hostile payloads without accepting a partial queue mutation", () => {
    const queue = new BrowserQueue();
    for (const input of [null, "text", new SharedArrayBuffer(1), new Uint8Array(1)]) {
        expect(() => queue.push(input)).toThrow("ExpectedUnsharedUint8Array");
    }
    const detached = new ArrayBuffer(1);
    structuredClone(detached, { transfer: [detached] });
    expect(() => queue.push(detached)).toThrow(TypeError);
    expect(() => queue.push(new ArrayBuffer(ingress_bytes_max + 1))).toThrow("InputTooLarge");
    for (let index = 0; index < ingress_chunks_max + 1; index += 1) {
        queue.push(new ArrayBuffer(0));
    }
    expect(queue.peek(1)).toBeUndefined();
    queue.push(new Uint8Array([7]).buffer);
    expect(queue.peek(1)?.[0]).toBe(7);
});
