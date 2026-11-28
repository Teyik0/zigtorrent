import assert from "node:assert/strict";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { create_engine } from "@zigtorrent/sdk";

const result = await create_engine({ network_autostart: false });
assert.equal(result.error, null);
const api = result.data;
assert(api);
const root = await mkdtemp(join(tmpdir(), "zt-command-bridge-"));
let round = 0;
let handle: number | undefined;
let completed = 0;
async function batch(count: number) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const transfer = handle;
    assert(transfer !== undefined);
    const requests = Array.from({ length: count }, () => api.snapshot(transfer));
    try {
        const results = await Promise.race([
            Promise.all(requests),
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(
                    () => reject(new Error(`BridgeDeadline:${round}:${count}`)),
                    6000
                );
            }),
        ]);
        for (const value of results) {
            assert.equal(value.error, null);
            assert.equal(value.data?.handle, handle);
            completed += 1;
        }
    } finally {
        clearTimeout(timer);
    }
}
try {
    const started = await api.start({
        magnet: `magnet:?xt=urn:btih:${"0".repeat(40)}`,
        output_path: join(root, "unused"),
        timeout_ms: 1000,
    });
    assert.equal(started.error, null);
    handle = started.data ?? undefined;
    assert(handle);
    for (round = 0; round < 10_000; round += 1) {
        const count = [1, 2, 7][round % 3];
        assert(count !== undefined);
        await batch(count);
        if (round % 100 === 0) {
            await delay(1);
        }
    }
    console.log(JSON.stringify({ completed, result: "passed", root, rounds: round }));
} finally {
    if (handle !== undefined) {
        assert.equal((await api.remove(handle)).error, null);
    }
    assert.equal((await api.close()).error, null);
}
