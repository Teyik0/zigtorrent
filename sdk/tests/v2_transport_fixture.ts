import assert from "node:assert/strict";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { Engine } from "../src/types.ts";
import { block_bytes, type Fixture, fill } from "./large_v2_fixture.ts";
import { observe } from "./v2_utp_fixture.ts";

function payload(length: number, offset: number): Buffer {
    const bytes = Buffer.alloc(length);
    for (let begin = 0; begin < length; begin += block_bytes) {
        fill(bytes.subarray(begin, Math.min(begin + block_bytes, length)), offset + begin);
    }
    return bytes;
}

export async function materialize(
    directory: string,
    value: Fixture
): Promise<readonly [Buffer, Buffer]> {
    const [first, second] = value.trees.map((tree) => payload(tree.length, tree.offset));
    assert(first && second);
    await mkdir(join(directory, "nested"), { recursive: true });
    await writeFile(join(directory, "a"), first);
    await writeFile(join(directory, "nested/c"), second);
    await writeFile(join(directory, "nested/empty"), new Uint8Array());
    return [first, second];
}

export async function exact(directory: string, expected: readonly [Buffer, Buffer]): Promise<void> {
    assert.deepEqual(await readFile(join(directory, "a")), expected[0]);
    assert.deepEqual(await readFile(join(directory, "nested/c")), expected[1]);
    assert.equal((await readFile(join(directory, "nested/empty"))).length, 0);
}

export async function complete(
    engine: Engine,
    handle: number,
    length_bytes: number,
    written_bytes = BigInt(length_bytes)
): Promise<void> {
    const completed = await observe(engine, handle, (snapshot) => snapshot.state === "complete");
    assert.equal(completed.verified_bytes, BigInt(length_bytes));
    assert.equal(completed.written_bytes, written_bytes);
}
