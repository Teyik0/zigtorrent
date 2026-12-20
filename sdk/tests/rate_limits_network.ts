import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { type Format, payload } from "./live_peer_fixture.ts";
import { engine } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";

async function stalled(api: Engine, source: number, receiver: number): Promise<void> {
    await delay(75);
    const snapshot = unwrap(await api.snapshot(receiver));
    assert.equal(snapshot.state, "running", snapshot.error?.message ?? "RateTransferFailed");
    assert.equal(snapshot.received_bytes, 0n);
    assert.equal(unwrap(await api.snapshot(source)).uploaded_bytes, 0n);
}

async function release(
    api: Engine,
    source: number,
    receiver: number,
    payload_bytes: number
): Promise<void> {
    unwrap(
        await api.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: 0 }, source)
    );
    unwrap(await api.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: 32_768 }));
    await stalled(api, source, receiver);
    unwrap(
        await api.set_rate_limits({ download_limit_bytes_s: 0, upload_limit_bytes_s: -1 }, receiver)
    );
    unwrap(await api.pause(receiver));
    unwrap(await api.resume(receiver));
    assert.equal(unwrap(await api.rate_limits(receiver)).download_limit_bytes_s, 0);
    unwrap(
        await api.set_rate_limits(
            { download_limit_bytes_s: -1, upload_limit_bytes_s: 32_768 },
            source
        )
    );
    await stalled(api, source, receiver);
    const window = { payload_bytes, started_ms: performance.now() };
    unwrap(
        await api.set_rate_limits(
            { download_limit_bytes_s: 32_768, upload_limit_bytes_s: -1 },
            receiver
        )
    );
    await rate_completion(api, receiver, window);
}

async function rate_completion(
    api: Engine,
    handle: number,
    window: Readonly<{ payload_bytes: number; started_ms: number }>
): Promise<void> {
    const { payload_bytes, started_ms } = window;
    const minimum_ms = Math.max(0, ((payload_bytes - 32_768) / 32_768) * 1000 - 150);
    const finish_ms = started_ms + Math.ceil(payload_bytes / 32_768) * 1000 + 5000;
    while (performance.now() < finish_ms) {
        const snapshot = unwrap(await api.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "RateTransferFailed");
        if (snapshot.state === "complete") {
            assert(performance.now() - started_ms >= minimum_ms, "RateLimitExceeded");
            assert.equal(snapshot.received_bytes, BigInt(payload_bytes));
            return;
        }
        await delay(10);
    }
    const snapshot = unwrap(await api.snapshot(handle));
    throw new Error(
        `RateTransferDeadline:${JSON.stringify(snapshot, (_key, value) =>
            typeof value === "bigint" ? value.toString() : value
        )}`
    );
}

async function scenario(api: Engine, base: string, format: Format, transport: "tcp" | "utp") {
    const directory = join(base, `${format}-${transport}`);
    await mkdir(directory);
    const value = await payload(directory, format);
    const output_path = join(directory, "download");
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        unwrap(await api.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: 0 }));
        source = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport,
            })
        );
        const source_handle = source;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (s) => s.listening
        );
        assert(ready.bound_address);
        receiver = unwrap(
            await api.start({
                magnet: `magnet:?${value.topic}&x.pe=${ready.bound_address}`,
                output_path,
                peer_timeout_ms: 10_000,
                timeout_ms: 30_000,
                transport,
            })
        );
        const handle = receiver;
        await until(
            () => api.metadata(handle),
            (result) => result.error === null
        );
        await stalled(api, source, receiver);
        const payload_bytes = value.data.reduce((sum, bytes) => sum + bytes.length, 0);
        await release(api, source, receiver, payload_bytes);
        let expected_bytes = 0n;
        for (const [index, path] of value.paths.entries()) {
            const expected = value.data[index];
            assert(expected);
            assert.deepEqual(
                await readFile(path ? join(output_path, path) : output_path),
                expected
            );
            expected_bytes += BigInt(expected.length);
        }
        assert.equal(unwrap(await api.snapshot(source)).uploaded_bytes, expected_bytes);
        unwrap(await api.remove(receiver));
        receiver = undefined;
        assert.equal((await api.rate_limits(handle)).error?.code, "InvalidTransferHandle");
        console.log(
            `SDK rate limits ${format}/${transport}: exact bytes, metadata while upload zero, live global/local quotas, pause/resume and stale handle passed`
        );
    } finally {
        if (receiver !== undefined) {
            unwrap(await api.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await api.remove(source));
        }
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const api = await engine(runtime, addon);
const directory = await mkdtemp(join(tmpdir(), "zt-rate-limits-"));
try {
    assert.deepEqual(unwrap(await api.rate_limits()), {
        download_limit_bytes_s: -1,
        upload_limit_bytes_s: -1,
    });
    for (const format of ["v1", "v2", "hybrid"] as const) {
        for (const transport of ["tcp", "utp"] as const) {
            await scenario(api, directory, format, transport);
        }
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
