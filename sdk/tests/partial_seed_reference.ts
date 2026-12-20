import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createSocket } from "node:dgram";
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { data, info_hash, torrent, until } from "./auto_seed_fixture.ts";
import { endpoint, listening } from "./partial_seed_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { fixture } from "./v2_file_policy_fixture.ts";
import { bounded } from "./v2_peer_fixture.ts";

type Transport = "tcp" | "utp";
type Format = "v1" | "v2" | "hybrid-v2" | "hybrid-v1";
type Dataset = {
    torrent: Buffer;
    hash: Buffer;
    identity: "v1" | "v2";
    name: string;
    entries: readonly (readonly [string, Buffer])[];
};
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
const chosen = process.argv.find((arg) => arg.startsWith("--case="))?.slice(7) ?? "all";
const dynamic = process.argv.includes("--dynamic");

function dataset(format: Format): Dataset {
    if (format === "v1") {
        return {
            entries: [
                ["a", data.subarray(0, 5000)],
                ["nested/b", data.subarray(5000, 12_000)],
                ["empty", Buffer.alloc(0)],
                ["nested/c", data.subarray(12_000)],
            ],
            hash: info_hash,
            identity: "v1",
            name: "bundle",
            torrent,
        };
    }
    const value = fixture(format !== "v2");
    const identity = format === "hybrid-v1" ? "v1" : "v2";
    return {
        entries: [
            ["a", value.data[0]],
            ["nested/c", value.data[1]],
            ["nested/empty", Buffer.alloc(0)],
        ],
        hash: identity === "v1" ? value.hash_v1 : value.hash,
        identity,
        name: "policy",
        torrent: value.torrent,
    };
}

async function files(directory: string, value: Dataset): Promise<void> {
    await mkdir(join(directory, "nested"), { recursive: true });
    for (const [name, bytes] of value.entries) {
        await writeFile(join(directory, name), bytes);
    }
}

async function origin(api: Engine, directory: string, value: Dataset, transport: Transport) {
    const source = join(directory, "origin");
    await files(source, value);
    const handle = unwrap(
        await api.start_seed({
            announce_trackers: false,
            source_path: source,
            torrent: value.torrent,
            transport,
        })
    );
    try {
        const ready = await until(
            async () => unwrap(await api.snapshot(handle)),
            (snapshot) => {
                assert.notEqual(
                    snapshot.state,
                    "failed",
                    snapshot.error?.message ?? "OriginFailed"
                );
                return snapshot.listening;
            }
        );
        assert(ready.bound_address);
        return { address: ready.bound_address, handle };
    } catch (error) {
        unwrap(await api.remove(handle));
        throw error;
    }
}

async function start(
    api: Engine,
    value: Dataset,
    address: string,
    output_path: string,
    transport: Transport,
    format: Format
): Promise<number> {
    const options = {
        dynamic_selection: dynamic,
        output_path,
        seed_after_download: { listen_address: "127.0.0.1:0", peer_timeout_ms: 3000 },
        timeout_ms: 6000,
        transport,
    };
    if (format === "v2") {
        return unwrap(
            await api.start_v2({
                ...options,
                peer_address: address,
                selected_files: [0],
                torrent: value.torrent,
            })
        );
    }
    const hash =
        value.identity === "v1"
            ? `btih:${value.hash.toString("hex")}`
            : `btmh:1220${value.hash.toString("hex")}`;
    return unwrap(
        await api.start({ ...options, magnet: `magnet:?xt=urn:${hash}&x.pe=${address}&so=0` })
    );
}

async function run_reference(
    value: Dataset,
    directory: string,
    address: string,
    transport: Transport
): Promise<void> {
    assert(reference, "Expected --reference=/path/to/new/partial-helper");
    const metadata = join(directory, "reference.torrent");
    const destination = join(directory, "reference");
    await writeFile(metadata, value.torrent);
    await mkdir(destination);
    const child = spawn(reference, [transport, metadata, destination, address, value.identity], {
        stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    let failure: Error | undefined;
    child.stdout.on("data", (bytes: Buffer) => {
        if (stdout.length + bytes.length > 4096) {
            failure ??= new Error("ReferenceStdoutCapacity");
            child.kill("SIGKILL");
        } else {
            stdout += bytes.toString();
        }
    });
    child.stderr.on("data", (bytes: Buffer) => {
        if (stderr.length + bytes.length > 65_536) {
            failure ??= new Error("ReferenceStderrCapacity");
            child.kill("SIGKILL");
        } else {
            stderr += bytes.toString();
        }
    });
    const closed = new Promise<number | null>((ready, reject) => {
        child.once("error", reject);
        child.once("close", ready);
    });
    try {
        assert.equal(await bounded(closed, 28_000), 0, stderr);
        assert.equal(failure, undefined);
        check_result(JSON.parse(stdout), value, transport);
        process.stdout.write(`${stdout.trim()}\n`);
        await exact_reference(destination, value);
    } catch (error) {
        throw new Error(`PartialReference:${transport}:${value.name}:${stderr}`, { cause: error });
    } finally {
        if (child.exitCode === null && child.signalCode === null) {
            child.kill("SIGKILL");
        }
        await bounded(closed, 1500);
    }
}

function check_result(result: Record<string, unknown>, value: Dataset, transport: Transport) {
    const expected = value.entries[0]?.[1];
    assert(expected);
    assert.equal(result.version, "2.1.2.0");
    assert.equal(result.transport, transport);
    assert.equal(result.bootstrap_identity, value.identity);
    assert.equal(result.selected_bytes, expected.length);
    assert(Number(result.downloaded_bytes) >= expected.length);
    assert.equal(result.full_seed, false);
    assert.equal(result.metadata_received, true);
    assert.equal(result.flushed, true);
    assert.equal(result.peers_drained, true);
}

async function exact_reference(directory: string, value: Dataset): Promise<void> {
    const root = join(directory, value.name);
    assert.deepEqual(await readFile(join(root, "a")), value.entries[0]?.[1]);
    for (const [name] of value.entries.slice(1)) {
        await assert.rejects(stat(join(root, name)), { code: "ENOENT" });
    }
}

async function rebind(address: string, transport: Transport): Promise<void> {
    const port = Number(address.split(":").at(-1));
    if (transport === "tcp") {
        const server = createServer();
        await bounded(
            new Promise<void>((ready, reject) => {
                server.once("error", reject);
                server.listen(port, "127.0.0.1", ready);
            })
        );
        await bounded(new Promise<void>((ready) => server.close(() => ready())));
        return;
    }
    const socket = createSocket("udp4");
    try {
        await bounded(
            new Promise<void>((ready, reject) => {
                socket.once("error", reject);
                socket.bind(port, "127.0.0.1", ready);
            })
        );
    } finally {
        await bounded(new Promise<void>((ready) => socket.close(ready)));
    }
}

async function scenario(api: Engine, directory: string, format: Format, transport: Transport) {
    const value = dataset(format);
    const source = await origin(api, directory, value, transport);
    let source_live = true;
    let handle: number | undefined;
    try {
        const output = join(directory, "download");
        handle = await start(api, value, source.address, output, transport, format);
        const active_handle = handle;
        const ready = dynamic
            ? await until(
                  async () => unwrap(await api.snapshot(active_handle)),
                  (snapshot) => {
                      assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
                      return snapshot.listening && snapshot.state === "complete";
                  }
              )
            : await listening(api, handle);
        const address = dynamic ? ready.bound_address : endpoint(ready);
        assert(address);
        assert.equal(ready.mode, dynamic ? "download" : "seed");
        unwrap(await api.remove(source.handle));
        source_live = false;
        await rm(join(directory, "origin"), { recursive: true });
        await run_reference(value, directory, address, transport);
        const final = unwrap(await api.snapshot(handle));
        assert.equal(final.state, "complete");
        assert(final.uploaded_bytes > 0n);
        assert.equal(final.received_bytes, ready.received_bytes);
        await until(
            async () => unwrap(await api.snapshot(active_handle)),
            (snapshot) => snapshot.active_connections === 0
        );
        for (const [name] of value.entries.slice(1)) {
            await assert.rejects(stat(join(output, name)), { code: "ENOENT" });
        }
        unwrap(await api.remove(handle));
        handle = undefined;
        await rebind(address, transport);
    } finally {
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        if (source_live) {
            unwrap(await api.remove(source.handle));
        }
    }
}

async function main(): Promise<void> {
    assert(reference, "Expected --reference=/path/to/new/partial-helper");
    assert(reference, "Expected --reference=/path/to/new/partial-helper");
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const api: Engine = unwrap(
        await (runtime === "bun"
            ? binding.create_bun_engine(addon, { network_autostart: false })
            : binding.create_native_engine(addon, { network_autostart: false }))
    );
    const directory = await mkdtemp(join(tmpdir(), "zt-partial-reference-"));
    let count = 0;
    try {
        for (const transport of ["tcp", "utp"] as const) {
            for (const format of ["v1", "v2", "hybrid-v2", "hybrid-v1"] as const) {
                const name = `${transport}/${format}`;
                if (chosen !== "all" && chosen !== name) {
                    continue;
                }
                await scenario(api, join(directory, String(count++)), format, transport);
                process.stdout.write(`${name} libtorrent 2.1.2.0 passed\n`);
            }
        }
        assert(count > 0, `UnknownCase:${chosen}`);
        process.stdout.write(
            `SDK ${dynamic ? "dynamic" : "partial"} reference ${runtime}: ${count} cases passed\n`
        );
    } finally {
        unwrap(await api.close());
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
