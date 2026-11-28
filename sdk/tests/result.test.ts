import { expect, test } from "bun:test";
import { capture, capture_async } from "../src/result";

test("SDK error capture cannot reject or recurse through hostile error accessors", async () => {
    const hostile = new Proxy(
        {},
        {
            has: () => {
                throw new Error("Trap");
            },
        }
    );
    const direct = capture(() => {
        throw hostile;
    });
    expect(direct.error?.code).toBe("NativeFailure");
    expect(direct.error?.cause).toBe(hostile);
    expect(Object.isFrozen(direct.error)).toBe(true);
    const error = new Error("original");
    Object.defineProperty(error, "message", {
        get: () => {
            throw hostile;
        },
    });
    const asynchronous = await capture_async(() => Promise.reject(error));
    expect(asynchronous.error?.code).toBe("NativeFailure");
    expect(asynchronous.error?.cause).toBe(error);
    expect(Object.isFrozen(asynchronous.error)).toBe(true);
});

test("SDK structured errors capture each getter once and preserve the original cause", () => {
    let reads = 0;
    const original = new Error("storage");
    const structured = {
        cause: original,
        get code() {
            reads += 1;
            return "HashMismatch";
        },
        message: "detail",
    };
    const result = capture(() => {
        throw structured;
    });
    expect(reads).toBe(1);
    expect(result.error?.code).toBe("HashMismatch");
    expect(result.error?.message).toBe("detail");
    expect(result.error?.cause).toBe(original);
    expect(Object.isFrozen(result.error)).toBe(true);
});
