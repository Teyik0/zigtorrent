import assert from "node:assert/strict";
import { mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, LsdSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { observe } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const root = await mkdtemp(join(tmpdir(), `zt-lsd-auto-${runtime}-`));
const engine = unwrap(await module.create_engine({ native_path: addon, network_autostart: false }));
const stages: string[] = [];

async function polled(engine: Engine, cycles: bigint): Promise<LsdSnapshot> {
    for (let attempt = 0; attempt < 1000; attempt++) {
        const status = unwrap(await engine.lsd_snapshot());
        assert.equal(status.phase, "running", status.error?.message ?? "");
        if (status.poll_cycles >= cycles) {
            return status;
        }
        await delay(1);
    }
    throw new Error("LsdAutomaticPollDeadline");
}

async function automatic(): Promise<void> {
    assert.equal(unwrap(await engine.lsd_start({ enabled: false })).phase, "disabled");
    const started = await engine.lsd_start();
    if (process.platform === "win32") {
        assert.equal(started.error?.code, "LsdMulticastUnsupported");
        stages.push("automatic-multicast-explicitly-unsupported");
        return;
    }
    if (!["darwin", "linux"].includes(process.platform)) {
        assert.equal(started.error?.code, "LsdInterfaceEnumerationUnsupported");
        stages.push("automatic-enumeration-explicitly-unsupported");
        return;
    }
    const status = unwrap(started);
    assert.equal(status.phase, "running");
    assert(status.interfaces_active > 0 && status.interfaces_active <= 16);
    stages.push(`automatic-memberships-${status.interfaces_active}`);
    const source = join(root, "payload");
    await writeFile(source, "abc");
    for (const private_torrent of [false, true]) {
        const torrent = unwrap(
            await engine.create_torrent({
                path: source,
                private_torrent,
                trackers: private_torrent ? ["http://127.0.0.1:1/announce"] : undefined,
            })
        );
        await writeFile(join(root, `${private_torrent ? "private" : "public"}.torrent`), torrent);
        const handle = unwrap(
            await engine.start_seed({ announce_trackers: false, source_path: source, torrent })
        );
        await observe(engine, handle, (value) => value.listening);
        const before = unwrap(await engine.lsd_snapshot());
        const after = await polled(engine, before.poll_cycles + 3n);
        assert.equal(after.sent_packets, 0n);
        assert.equal(after.failed_sends, 0n);
        stages.push(private_torrent ? "private-no-emission" : "loopback-listener-no-lan-emission");
        unwrap(await engine.remove(handle));
    }
    assert.equal(unwrap(await engine.lsd_stop()).interfaces_active, 0);
    const restarted = unwrap(await engine.lsd_start({}));
    assert.equal(restarted.interfaces_active, status.interfaces_active);
    assert.equal(unwrap(await engine.lsd_stop()).interfaces_active, 0);
    stages.push("cached-restart-and-stop");
}

try {
    await automatic();
} finally {
    unwrap(await engine.close());
    const result = { performance_qualified: false, root, runtime, stages };
    await writeFile(join(root, "result.json"), `${JSON.stringify(result, null, 2)}\n`);
    console.log(JSON.stringify(result));
}
