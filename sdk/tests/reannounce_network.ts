import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { check_manual_dht_seed } from "./dht_seed.ts";
import { check_manual_download_tracker } from "./download_tracker.ts";
import { engine } from "./metadata_persistence_fixture.ts";
import { check_seed_tracker, create_tracker } from "./seed_tracker.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";
import { fixture, names } from "./v2_file_policy_fixture.ts";

async function v2_seed(api: Engine, directory: string, hybrid: boolean, transport: "tcp" | "utp") {
    const value = fixture(hybrid);
    const source_path = join(directory, `${hybrid}-${transport}`);
    await mkdir(join(source_path, "nested"), { recursive: true });
    for (const [index, name] of names.entries()) {
        await writeFile(join(source_path, name), value.data[index] ?? Buffer.alloc(0));
    }
    const tracker = await create_tracker(
        value.hash.subarray(0, 20),
        3600,
        hybrid ? value.hash_v1 : undefined
    );
    let handle: number | undefined;
    try {
        const url = `udp://127.0.0.1:${tracker.socket.address().port}`;
        const torrent = Buffer.concat([
            Buffer.from(`d8:announce${url.length}:${url}`),
            value.torrent.subarray(1),
        ]);
        const active_handle = unwrap(await api.start_seed({ source_path, torrent, transport }));
        handle = active_handle;
        await until(
            async () => unwrap(await api.snapshot(active_handle)),
            (snapshot) => {
                assert.notEqual(
                    snapshot.state,
                    "failed",
                    snapshot.error?.message ?? "TransferFailed"
                );
                return snapshot.listening && snapshot.tracker.announces === 1;
            }
        );
        for (const result of await Promise.all([
            api.reannounce(handle),
            api.reannounce(handle),
            api.reannounce(handle),
        ])) {
            unwrap(result);
        }
        await until(
            async () => unwrap(await api.snapshot(active_handle)),
            (snapshot) => snapshot.tracker.announces === 2
        );
        assert.equal(tracker.failure, undefined);
        assert.deepEqual(tracker.events, [2, 0]);
        if (tracker.mirror) {
            await until(
                () => tracker.mirror?.events ?? [],
                (events) => events.length === 2
            );
            assert.deepEqual(tracker.mirror.events, [2, 0]);
        }
        unwrap(await api.pause(handle));
        await tracker_stopped(
            () => tracker.events,
            () => (tracker.mirror ?? tracker).events
        );
        assert.deepEqual(tracker.events, [2, 0, 3]);
        assert.deepEqual(tracker.mirror?.events ?? [2, 0, 3], [2, 0, 3]);
        assert.equal(tracker.failure, undefined);
        assert.equal((await api.reannounce(handle)).error?.code, "TransferNotRunning");
        unwrap(await api.remove(handle));
        assert.equal((await api.reannounce(handle)).error?.code, "InvalidTransferHandle");
        handle = undefined;
        console.log(`tracker reannounce seed/${transport}/${hybrid ? "hybrid" : "v2"}: passed`);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        tracker.socket.close();
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const directory = await mkdtemp(join(tmpdir(), "zt-reannounce-"));
const api = await engine(runtime, addon);
try {
    await check_manual_dht_seed(api, directory, false);
    await check_manual_dht_seed(api, directory, true);
    await check_manual_download_tracker(api, directory);
    const source_path = join(directory, "v1-source");
    await writeFile(source_path, "abc");
    const info = Buffer.concat([
        Buffer.from("d6:lengthi3e4:name1:x12:piece lengthi4e6:pieces20:"),
        createHash("sha1").update("abc").digest(),
        Buffer.from("e"),
    ]);
    await check_seed_tracker(api, source_path, info, createHash("sha1").update(info).digest(), {
        manual: true,
    });
    for (const hybrid of [false, true]) {
        for (const transport of ["tcp", "utp"] as const) {
            await v2_seed(api, directory, hybrid, transport);
        }
    }
    console.log(
        `tracker reannounce ${runtime}: download, resume, seeds, inactive and stale passed`
    );
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
