import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { fixture, magnet, names, observe, Process } from "./v2_utp_fixture.ts";

const ready_pattern = /^listening: (?<address>(?:127\.0\.0\.1|\[::1\]):\d+)\n/u;
const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
if (!reference) {
    throw new Error("IncomingOnlyReferenceRequired");
}
const root = await mkdtemp(join(tmpdir(), `zt-seed-outgoing-${runtime}-`));
console.log(JSON.stringify({ phase: "starting", root, runtime }));
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const engine = unwrap(await module.create_engine({ native_path: addon, network_autostart: false }));
const inspector = unwrap(await module.create_inspector({ native_path: addon }));
const results: { family: string; format: string; mode: string; transport: string }[] = [];

async function address(child: Process): Promise<string> {
    for (let attempt = 0; attempt < 1000; attempt += 1) {
        const match = ready_pattern.exec(child.output);
        if (match?.groups?.address) {
            return match.groups.address;
        }
        assert.equal(child.child.exitCode, null, child.errors);
        await delay(5);
    }
    throw new Error("IncomingOnlyListenerTimeout");
}

async function transfer(
    options: Readonly<{
        handle: number;
        state: "running" | "complete";
        mode: "seed" | "auto";
        format: string;
        transport: string;
        family: string;
        torrent_path: string;
        name: string;
        expected: Buffer[];
    }>
): Promise<void> {
    const { handle, state, mode, format, transport, family, torrent_path, name, expected } =
        options;
    assert(reference);
    const label = `${format}-${transport}-${mode}-${family}`;
    const output = join(root, label);
    await mkdir(output);
    const child = new Process(reference, [torrent_path, output, transport, family]);
    try {
        const peer = await address(child);
        const result = unwrap(await engine.connect_peer(handle, peer));
        assert.equal(result.state, state);
        assert.equal(result.mode, "seed");
        assert.equal(await bounded(child.closed, 20_000), 0, child.errors);
        assert(child.output.includes('"outgoing_tcp":false'));
        assert(child.output.includes('"outgoing_utp":false'));
        for (const [index, path] of names.entries()) {
            assert.deepEqual(await readFile(join(output, name, path)), expected[index]);
        }
        const snapshot = await observe(engine, handle, (value) => value.active_connections === 0);
        assert.equal(snapshot.listening, true);
        assert.equal(snapshot.connections_accepted, 0);
        assert(
            snapshot.uploaded_bytes >=
                expected.reduce((total, bytes) => total + BigInt(bytes.length), 0n)
        );
        results.push({ family, format, mode, transport });
    } finally {
        await writeFile(join(root, `${label}.stdout.log`), child.output);
        await writeFile(join(root, `${label}.stderr.log`), child.errors);
        await child.stop();
    }
}

try {
    for (const format of ["v1", "v2", "hybrid"]) {
        const value = await fixture(format === "hybrid");
        const source = join(value.directory, "expected");
        const expected = await Promise.all(names.map((name) => readFile(join(source, name))));
        const torrent =
            format === "v1"
                ? unwrap(await engine.create_torrent({ path: source, piece_length_bytes: 16_384 }))
                : value.torrent;
        for (const key of ["8:announce", "13:announce-list", "8:url-list", "9:httpseeds"]) {
            assert(!Buffer.from(torrent).includes(key), `UnexpectedDiscoveryRoute:${key}`);
        }
        const metadata = unwrap(inspector.inspect(torrent));
        const torrent_path = join(root, `${format}.torrent`);
        await writeFile(torrent_path, torrent);
        for (const transport of ["tcp", "utp"] as const) {
            const handle = unwrap(
                await engine.start_seed({
                    announce_trackers: false,
                    peer_timeout_ms: 3000,
                    source_path: source,
                    torrent,
                    transport,
                })
            );
            try {
                await observe(engine, handle, (snapshot) => snapshot.listening);
                unwrap(await engine.connect_peer(handle, "127.0.0.1:1"));
                for (const family of ["ipv4", "ipv6"]) {
                    await transfer({
                        expected,
                        family,
                        format,
                        handle,
                        mode: "seed",
                        name: metadata.name,
                        state: "running",
                        torrent_path,
                        transport,
                    });
                    const paused = unwrap(await engine.pause(handle));
                    assert.equal(paused.state, "paused");
                    assert.equal(paused.active_connections, 0);
                    assert.equal(
                        (await engine.connect_peer(handle, "127.0.0.1:1")).error?.code,
                        "TransferNotRunning"
                    );
                    unwrap(await engine.resume(handle));
                    await observe(engine, handle, (snapshot) => snapshot.listening);
                }
            } finally {
                unwrap(await engine.remove(handle));
            }
        }
        for (const transport of ["tcp", "utp"] as const) {
            const uri =
                format === "v1"
                    ? `magnet:?xt=urn:btih:${metadata.info_hash}&x.pe=127.0.0.1:1`
                    : magnet(value, "127.0.0.1:1", value.hash_v1 ? "dual" : "btmh");
            const handle = unwrap(
                await engine.start({
                    magnet: uri,
                    output_path: source,
                    resume_existing: true,
                    seed_after_download: { peer_timeout_ms: 3000 },
                    torrent,
                    transport,
                })
            );
            try {
                await observe(engine, handle, (snapshot) => snapshot.listening);
                for (const family of ["ipv4", "ipv6"]) {
                    await transfer({
                        expected,
                        family,
                        format,
                        handle,
                        mode: "auto",
                        name: metadata.name,
                        state: "complete",
                        torrent_path,
                        transport,
                    });
                }
                assert.equal(unwrap(await engine.snapshot(handle)).written_bytes, 0n);
            } finally {
                unwrap(await engine.remove(handle));
            }
        }
        for (const [index, name] of names.entries()) {
            assert.deepEqual(await readFile(join(source, name)), expected[index]);
        }
    }
    assert.equal(results.length, 24);
    await writeFile(
        join(root, "outcome.json"),
        JSON.stringify({ result: "passed", results, runtime }, null, 2)
    );
    console.log(
        JSON.stringify({ cases: results.length, result: "outgoing seed passed", root, runtime })
    );
} finally {
    unwrap(await engine.close());
}
