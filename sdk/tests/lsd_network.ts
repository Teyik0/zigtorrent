import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { appendFileSync } from "node:fs";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, LsdSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { observe, Process } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const root = await mkdtemp(join(tmpdir(), `zt-lsd-sdk-${runtime}-`));
console.log(JSON.stringify({ phase: "starting", reference, root, runtime }));
const payload = Buffer.alloc(262_161);
for (let index = 0; index < payload.length; index++) {
    payload[index] = index % 251;
}
await writeFile(join(root, "payload"), payload);
const configuration = { interfaces: [{ listen_address: "127.0.0.1:0", prefix_bits: 8 }] };
const results: string[] = [];

function fixture(private_torrent = false): { torrent: Buffer; hash: string } {
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < payload.length; offset += 16_384) {
        hashes.push(
            createHash("sha1")
                .update(payload.subarray(offset, offset + 16_384))
                .digest()
        );
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${payload.length}e4:name7:payload12:piece lengthi16384e6:pieces${hashes.length * 20}:`
        ),
        ...hashes,
        Buffer.from(private_torrent ? "7:privatei1ee" : "e"),
    ]);
    return {
        hash: createHash("sha1").update(info).digest("hex"),
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]),
    };
}

async function create(): Promise<Engine> {
    return unwrap(await module.create_engine({ native_path: addon, network_autostart: false }));
}

async function metadata_ready(engine: Engine, handle: number): Promise<void> {
    for (let attempt = 0; attempt < 1000; attempt++) {
        const value = await engine.metadata(handle);
        if (value.error === null) {
            return;
        }
        assert.equal(value.error.code, "MetadataNotReady");
        await delay(1);
    }
    throw new Error("LsdMetadataDeadline");
}

async function verified(engine: Engine, handle: number, path: string): Promise<void> {
    const snapshot = await observe(engine, handle, (value) => value.state === "complete", 15_000);
    assert.equal(snapshot.verified_bytes, BigInt(payload.length));
    assert.deepEqual(await readFile(path), payload);
    for (let offset = 0; offset < payload.length; offset += 65_536) {
        const length = Math.min(65_536, payload.length - offset);
        const bytes = unwrap(
            await engine.read(handle, {
                file_index: 0,
                length_bytes: length,
                offset_bytes: BigInt(offset),
            })
        );
        assert.deepEqual(Buffer.from(bytes), payload.subarray(offset, offset + length));
    }
}

async function multicast_unsupported(): Promise<void> {
    const engine = await create();
    try {
        const started = await engine.lsd_start(configuration);
        assert.equal(started.error?.code, "LsdMulticastUnsupported");
        results.push("multicast-explicitly-unsupported");
    } finally {
        unwrap(await engine.close());
    }
}

async function native_pair(): Promise<void> {
    const receiver = await create();
    let source: Process | undefined;
    try {
        const value = fixture();
        assert.equal(unwrap(await receiver.lsd_start(configuration)).phase, "running");
        const path = join(root, "native-output");
        const handle = unwrap(
            await receiver.start({
                keep_discovering: true,
                magnet: `magnet:?xt=urn:btih:${value.hash}`,
                output_path: path,
                timeout_ms: 15_000,
                torrent: value.torrent,
            })
        );
        await metadata_ready(receiver, handle);
        source = new Process(process.execPath, [
            fileURLToPath(import.meta.url),
            runtime,
            `--addon=${addon}`,
            "--source",
        ]);
        source.child.stdout?.on("data", (bytes: Buffer) => {
            appendFileSync(join(root, "native-source.stdout.log"), bytes);
        });
        source.child.stderr?.on("data", (bytes: Buffer) => {
            appendFileSync(join(root, "native-source.stderr.log"), bytes);
        });
        await phase(source, "ready");
        await verified(receiver, handle, path);
        assert(unwrap(await receiver.lsd_snapshot()).delivered_contacts > 0n);
        assert.equal(unwrap(await receiver.lsd_snapshot()).sent_packets, 0n);
        assert.equal(unwrap(await receiver.lsd_stop()).phase, "stopped");
        unwrap(await receiver.remove(handle));
        source.child.stdin?.write("stop\n");
        assert.equal(await bounded(source.closed, 5000), 0, source.errors);
        results.push("native-native-exact-no-peer-tracker-dht");
    } finally {
        await source?.stop();
        unwrap(await receiver.close());
    }
}

async function native_source(): Promise<void> {
    const engine = await create();
    try {
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(root, "payload"),
                torrent: fixture().torrent,
            })
        );
        await observe(engine, handle, (value) => value.listening);
        unwrap(await engine.lsd_start(configuration));
        console.log(JSON.stringify({ phase: "ready" }));
        const stopped = new Promise<Buffer>((resolve) => process.stdin.once("data", resolve));
        assert.equal((await bounded(stopped, 20_000)).toString(), "stop\n");
        assert(unwrap(await engine.lsd_snapshot()).sent_packets > 0n);
        unwrap(await engine.remove(handle));
        results.push("native-source-announced");
    } finally {
        process.stdin.pause();
        unwrap(await engine.close());
    }
}

async function private_seed(): Promise<void> {
    const engine = await create();
    try {
        const disabled = unwrap(await engine.lsd_start({ enabled: false, interfaces: [] }));
        assert.equal(disabled.phase, "disabled");
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: join(root, "payload"),
                torrent: fixture(true).torrent,
            })
        );
        await observe(engine, handle, (value) => value.listening);
        unwrap(await engine.lsd_start(configuration));
        let status: LsdSnapshot = unwrap(await engine.lsd_snapshot());
        for (let attempt = 0; attempt < 1000 && status.poll_cycles < 3n; attempt++) {
            await delay(1);
            status = unwrap(await engine.lsd_snapshot());
        }
        assert(status.poll_cycles >= 3n);
        assert.equal(status.sent_packets, 0n);
        assert.equal(status.failed_sends, 0n);
        assert.equal(status.delivered_contacts, 0n);
        unwrap(await engine.remove(handle));
        results.push("private-seed-no-announce");
    } finally {
        unwrap(await engine.close());
    }
}

async function phase(child: Process, name: string): Promise<void> {
    for (const finish = Date.now() + 6000; Date.now() < finish; ) {
        if (child.output.includes(`"phase":"${name}"`)) {
            return;
        }
        assert.equal(child.child.exitCode, null, child.errors);
        await delay(5);
    }
    throw new Error(`LsdCppPhaseDeadline:${name}:${child.errors}`);
}

function cpp(mode: string, torrent: string, path: string): Process {
    assert(reference);
    const child = new Process(reference, [mode, torrent, path]);
    child.child.stdout?.on("data", (bytes: Buffer) => {
        appendFileSync(join(root, `${mode}.cpp.stdout.log`), bytes);
    });
    child.child.stderr?.on("data", (bytes: Buffer) => {
        appendFileSync(join(root, `${mode}.cpp.stderr.log`), bytes);
    });
    return child;
}

async function cpp_transfer(mode: "seed" | "download"): Promise<void> {
    const engine = await create();
    const value = fixture();
    const torrent_path = join(root, `${mode}.torrent`);
    await writeFile(torrent_path, value.torrent);
    const target = mode === "seed" ? root : join(root, "cpp-output");
    if (mode === "download") {
        await mkdir(target);
    }
    const child = cpp(mode, torrent_path, target);
    try {
        await phase(child, "ready");
        if (mode === "download") {
            const handle = unwrap(
                await engine.start_seed({
                    announce_trackers: false,
                    source_path: join(root, "payload"),
                    torrent: value.torrent,
                })
            );
            await observe(engine, handle, (value) => value.listening);
            unwrap(await engine.lsd_start(configuration));
            child.child.stdin?.write("announce\n");
            await phase(child, "complete");
            assert.equal(await bounded(child.closed, 15_000), 0, child.errors);
            assert.deepEqual(await readFile(join(target, "payload")), payload);
            const status = unwrap(await engine.lsd_snapshot());
            assert(status.sent_packets > 0n);
            assert(status.delivered_contacts > 0n || child.output.includes('"phase":"lsd_peer"'));
            unwrap(await engine.remove(handle));
        } else {
            unwrap(await engine.lsd_start(configuration));
            const path = join(root, "cpp-native-output");
            const handle = unwrap(
                await engine.start({
                    keep_discovering: true,
                    magnet: `magnet:?xt=urn:btih:${value.hash}`,
                    output_path: path,
                    timeout_ms: 15_000,
                    torrent: value.torrent,
                })
            );
            await metadata_ready(engine, handle);
            child.child.stdin?.write("announce\n");
            await phase(child, "announced");
            await verified(engine, handle, path);
            assert(unwrap(await engine.lsd_snapshot()).delivered_contacts > 0n);
            unwrap(await engine.remove(handle));
            child.child.stdin?.write("stop\n");
            assert.equal(await bounded(child.closed, 5000), 0, child.errors);
        }
        results.push(`cpp-${mode}-exact-lsd-only`);
    } finally {
        await child.stop();
        unwrap(await engine.close());
    }
}

try {
    if (process.platform === "win32") {
        await multicast_unsupported();
    } else if (process.argv.includes("--source")) {
        await native_source();
    } else {
        await native_pair();
        await private_seed();
        if (reference) {
            await cpp_transfer("seed");
            await cpp_transfer("download");
        }
    }
} finally {
    const result = {
        cpp_interop: reference !== undefined,
        performance_qualified: false,
        results,
        root,
        runtime,
    };
    await writeFile(join(root, "result.json"), `${JSON.stringify(result, null, 2)}\n`);
    console.log(JSON.stringify(result));
}
