import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { access, cp, mkdir, mkdtemp, open, readFile, rm, truncate } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { until } from "./auto_seed_fixture.ts";
import { hash, info, Pair } from "./file_policy_fixture.ts";
import {
    type Config,
    child,
    engine,
    type Runtime,
    validate_export,
} from "./metadata_persistence_fixture.ts";
import { DataOnlyPeer } from "./metadata_persistence_peer.ts";
import { PartialTracker } from "./partial_seed_tracker.ts";
import { unwrap } from "./unwrap.ts";

const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../native/zigtorrent.node", import.meta.url))
);
const cli = resolve(
    process.argv.find((value) => value.startsWith("--cli="))?.slice(6) ??
        fileURLToPath(new URL("../../zig-out/bin/zigtorrent", import.meta.url))
);
const chosen = process.argv.find((value) => value.startsWith("--case="))?.slice(7) ?? "all";

async function admission(runtime: Runtime): Promise<void> {
    const api = await engine(runtime, addon);
    try {
        assert.equal((await api.export_torrent(1)).error?.code, "InvalidTransferHandle");
    } finally {
        unwrap(await api.close());
    }
}

async function close_source(pair: Pair, tracker: PartialTracker, failure: unknown): Promise<void> {
    const results = await Promise.allSettled([pair.close(), tracker.close()]);
    const errors = results
        .filter((result) => result.status === "rejected")
        .map((result) => result.reason);
    if (errors.length > 0) {
        throw new AggregateError(
            failure === undefined ? errors : [failure, ...errors],
            "SourceCleanupFailed"
        );
    }
}

async function produce(
    runtime: Runtime,
    directory: string,
    transport: "tcp" | "utp"
): Promise<Config> {
    await mkdir(directory, { recursive: true });
    const pair = new Pair(transport);
    const tracker = new PartialTracker(hash);
    const config: Config = {
        addon,
        cli,
        magnet: "",
        output: join(directory, "download"),
        phase: "produce",
        report: join(directory, "produce.json"),
        runtime,
        torrent: join(directory, "saved.torrent"),
        transport,
    };
    let failure: unknown;
    try {
        await pair.listen(directory, cli);
        pair.release();
        await tracker.listen();
        config.tracker = tracker.url;
        config.magnet = `${pair.uri}&so=0,3&tr=${encodeURIComponent(tracker.url)}`;
        const report = await child(config, join(directory, "produce-config.json"));
        assert.notEqual(report.pid, process.pid);
        assert.equal(report.bitmap, 0xe0);
        assert.equal(report.total, "524289");
        assert(pair.model.metadata_count > 0);
        pair.healthy();
        tracker.healthy();
    } catch (error) {
        failure = error;
        throw error;
    } finally {
        await close_source(pair, tracker, failure);
    }
    await rm(join(directory, "source"), { force: true, recursive: true });
    await rm(join(directory, "source.torrent"), { force: true });
    validate_export(await readFile(config.torrent), config.tracker);
    return config;
}

async function offline(
    runtime: Runtime,
    directory: string,
    transport: "tcp" | "utp"
): Promise<Config> {
    const config = await produce(runtime, directory, transport);
    const prior = JSON.parse(await readFile(config.report, "utf8")) as { pid: number };
    const report = await child(
        {
            ...config,
            magnet: `magnet:?xt=urn:btih:${hash.toString("hex")}&so=0,3`,
            phase: "offline",
            report: join(directory, "offline.json"),
        },
        join(directory, "offline-config.json")
    );
    assert.notEqual(report.pid, prior.pid);
    assert.notEqual(report.pid, process.pid);
    assert.equal(report.bitmap, 0xe0);
    assert.equal(report.written, "0");
    return config;
}

async function legacy_without_import(runtime: Runtime, peer: DataOnlyPeer, directory: string) {
    const api = await engine(runtime, addon);
    let handle: number | undefined;
    try {
        handle = unwrap(
            await api.start({
                magnet: peer.uri(false),
                output_path: directory,
                peer_timeout_ms: 300,
                source_timeout_ms: 300,
                timeout_ms: 1000,
            })
        );
        const result = await until(
            async () => unwrap(await api.snapshot(handle ?? 0)),
            (value) => value.state === "failed"
        );
        assert.equal(result.state, "failed");
        assert.equal(peer.requests.length, 0);
        assert(peer.connections > 0);
        peer.healthy();
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await api.remove(handle));
            }
        } finally {
            unwrap(await api.close());
        }
    }
}

async function hostile(runtime: Runtime, peer: DataOnlyPeer, directory: string, torrent: Buffer) {
    const api = await engine(runtime, addon);
    const private_info = Buffer.concat([info.subarray(0, -1), Buffer.from("7:privatei1ee")]);
    const private_hash = createHash("sha1").update(private_info).digest("hex");
    const private_torrent = Buffer.concat([Buffer.from("d4:info"), private_info, Buffer.from("e")]);
    const cases = [
        {
            code: "InfoHashMismatch",
            magnet: peer.uri(false).replace(hash.toString("hex"), "00".repeat(20)),
            torrent,
        },
        {
            code: "PrivateTorrentUnsupported",
            magnet: peer.uri(false).replace(hash.toString("hex"), private_hash),
            torrent: private_torrent,
        },
    ];
    const { connections } = peer;
    const guard = new PartialTracker(hash);
    try {
        await guard.listen();
        for (const [index, value] of cases.entries()) {
            const output_path = join(directory, `hostile-${index}`);
            const result = await api.start({
                ...value,
                magnet: `${value.magnet}&tr=${encodeURIComponent(guard.url)}`,
                output_path,
            });
            assert.equal(result.error?.code, value.code);
            await assert.rejects(access(output_path), { code: "ENOENT" });
            assert.equal(peer.connections, connections);
            assert.equal(peer.requests.length, 0);
            assert.equal(guard.packets, 0);
            assert.equal(guard.events.length, 0);
        }
    } finally {
        try {
            unwrap(await api.close());
        } finally {
            await guard.close();
        }
    }
}

async function damage(directory: string): Promise<void> {
    const file = await open(join(directory, "high"), "r+");
    try {
        const original = Buffer.alloc(1);
        await file.read(original, 0, 1, 0);
        original[0] = ((original[0] ?? 0) + 1) % 256;
        await file.write(original, 0, 1, 0);
    } finally {
        await file.close();
    }
    await truncate(join(directory, "high"), 131_073);
}

async function data_only(runtime: Runtime, directory: string, config: Config): Promise<void> {
    const peer = new DataOnlyPeer();
    await peer.listen();
    try {
        await hostile(runtime, peer, directory, await readFile(config.torrent));
        await legacy_without_import(runtime, peer, join(directory, "legacy"));
        const base = peer.requests.length;
        const output = join(directory, "repair");
        await cp(config.output, output, { recursive: true });
        await damage(output);
        const repaired = await child(
            {
                ...config,
                magnet: peer.uri(true),
                output,
                phase: "repair",
                report: join(directory, "repair.json"),
                transport: "tcp",
            },
            join(directory, "repair-config.json")
        );
        assert.equal(repaired.written, "262144");
        const pieces = new Set(peer.requests.slice(base).map((request) => request.piece));
        assert.deepEqual(pieces, new Set([1, 2]));
        const full_base = peer.requests.length;
        const full = await child(
            {
                ...config,
                magnet: peer.uri(false),
                output: join(directory, "static"),
                phase: "static",
                report: join(directory, "static.json"),
                transport: "tcp",
            },
            join(directory, "static-config.json")
        );
        assert.equal(full.written, "524289");
        assert.deepEqual(
            new Set(peer.requests.slice(full_base).map((request) => request.piece)),
            new Set([0, 1, 2, 3, 4])
        );
        assert.equal(peer.extensions, 0);
        peer.healthy();
    } catch (error) {
        process.stderr.write(
            `MetadataPersistencePeer:${JSON.stringify({
                connections: peer.connections,
                extensions: peer.extensions,
                failure: String(peer.failure),
                requests: peer.requests,
            })}\n`
        );
        throw error;
    } finally {
        await peer.close();
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    await admission(runtime);
    if (process.argv.includes("--admission-only")) {
        process.stdout.write(`SDK metadata persistence ${runtime}: admission passed\n`);
        return;
    }
    assert(["all", "tcp", "utp", "data-only"].includes(chosen));
    const directory = await mkdtemp(join(tmpdir(), "zt-metadata-persistence-"));
    let count = 0;
    try {
        for (const transport of ["tcp", "utp"] as const) {
            if (
                chosen !== "all" &&
                chosen !== transport &&
                !(chosen === "data-only" && transport === "tcp")
            ) {
                continue;
            }
            const config = await offline(runtime, join(directory, transport), transport);
            count += 1;
            process.stdout.write(
                `SDK metadata persistence ${runtime} ${transport}/offline: passed\n`
            );
            if (transport === "tcp" && (chosen === "all" || chosen === "data-only")) {
                await data_only(runtime, directory, config);
                count += 2;
                process.stdout.write(
                    `SDK metadata persistence ${runtime} tcp/data-only static+repair: passed\n`
                );
            }
        }
    } finally {
        await rm(directory, { force: true, recursive: true });
    }
    process.stdout.write(`SDK metadata persistence ${runtime}: ${count} cases passed\n`);
}

await main();
