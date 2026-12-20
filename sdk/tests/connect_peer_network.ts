import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { type Format, payload, SilentPeer } from "./live_peer_fixture.ts";
import { completed, engine } from "./metadata_persistence_fixture.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { Process } from "./v2_utp_fixture.ts";

type Options = { format: Format; transport: "tcp" | "utp"; cached: boolean; restart: boolean };

type Payload = Awaited<ReturnType<typeof payload>>;

async function start_receiver(
    api: Engine,
    config: {
        address: string;
        output_path: string;
        options: Options;
        value: Payload;
    }
): Promise<number> {
    const initial = {
        output_path: config.output_path,
        peer_timeout_ms: 1000,
        source_timeout_ms: 1000,
        timeout_ms: 10_000,
        transport: config.options.transport,
    };
    return config.options.cached && config.options.format !== "v1"
        ? unwrap(
              await api.start_v2({
                  ...initial,
                  peer_address: config.address,
                  torrent: config.value.torrent,
              })
          )
        : unwrap(
              await api.start({
                  ...initial,
                  magnet: `magnet:?${config.value.topic}&x.pe=${config.address}`,
                  ...(config.options.cached ? { torrent: config.value.torrent } : {}),
              })
          );
}

async function inject(
    api: Engine,
    config: {
        handle: number;
        address: string;
        restart: boolean;
    }
): Promise<void> {
    assert.equal(
        (await api.connect_peer(config.handle, "localhost:1234")).error?.code,
        "InvalidEngineRequest"
    );
    assert.equal((await api.connect_peer(config.handle, "127.0.0.1:0")).error?.code, "InvalidPort");
    for (const result of await Promise.all([
        api.connect_peer(config.handle, config.address),
        api.connect_peer(config.handle, config.address),
    ])) {
        unwrap(result);
    }
    if (config.restart) {
        assert.equal(unwrap(await api.pause(config.handle)).state, "paused");
        assert.equal(
            (await api.connect_peer(config.handle, config.address)).error?.code,
            "TransferNotRunning"
        );
        unwrap(await api.resume(config.handle));
    }
}

async function scenario(api: Engine, base: string, options: Options): Promise<void> {
    const label = `${options.transport}-${options.format}-${options.cached}-${options.restart}`;
    const directory = join(base, label);
    await mkdir(directory);
    const value = await payload(directory, options.format);
    const silent = new SilentPeer(options.transport);
    const output_path = join(directory, "output");
    let source: number | undefined;
    let receiver: number | undefined;
    try {
        await silent.listen();
        source = unwrap(
            await api.start_seed({
                announce_trackers: false,
                source_path: value.source_path,
                torrent: value.torrent,
                transport: options.transport,
            })
        );
        const source_handle = source;
        const ready = await until(
            async () => unwrap(await api.snapshot(source_handle)),
            (snapshot) => snapshot.listening
        );
        assert(ready.bound_address);
        receiver = await start_receiver(api, {
            address: silent.address,
            options,
            output_path,
            value,
        });
        const handle = receiver;
        await until(
            () => silent.received,
            (received) => received !== 0
        );
        await inject(api, { address: ready.bound_address, handle, restart: options.restart });
        const done = await completed(api, handle);
        const bytes = value.data.reduce((total, item) => total + item.length, 0);
        assert.equal(done.verified_bytes, BigInt(bytes));
        assert.equal(done.written_bytes, BigInt(bytes));
        for (const [index, name] of value.paths.entries()) {
            assert.deepEqual(
                await readFile(name ? join(output_path, name) : output_path),
                value.data[index]
            );
        }
        unwrap(await api.remove(handle));
        receiver = undefined;
        assert.equal(
            (await api.connect_peer(handle, ready.bound_address)).error?.code,
            "InvalidTransferHandle"
        );
        const accepted_seed = unwrap(await api.connect_peer(source_handle, "127.0.0.1:1"));
        assert.equal(accepted_seed.handle, source_handle);
        assert.equal(accepted_seed.mode, "seed");
        assert.equal(accepted_seed.state, "running");
        console.log(`SDK live peer ${label}: passed`);
    } finally {
        if (receiver !== undefined) {
            unwrap(await api.remove(receiver));
        }
        if (source !== undefined) {
            unwrap(await api.remove(source));
        }
        await silent.close();
    }
}

async function reference_scenario(api: Engine, base: string, binary: string): Promise<void> {
    const directory = join(base, "cpp-utp");
    await mkdir(directory);
    const value = await payload(directory, "v1");
    await writeFile(join(directory, "x"), value.data[0] ?? Buffer.alloc(0));
    const torrent = join(directory, "source.torrent");
    await writeFile(torrent, value.torrent);
    const source = new Process(binary, ["seed", torrent, directory]);
    const silent = new SilentPeer("utp");
    let handle: number | undefined;
    const timer = setTimeout(() => source.child.kill("SIGKILL"), 15_000);
    try {
        await silent.listen();
        const address = await source.address();
        const receiver = unwrap(
            await api.start({
                magnet: `magnet:?${value.topic}&x.pe=${silent.address}`,
                output_path: join(directory, "output"),
                peer_timeout_ms: 1000,
                source_timeout_ms: 1000,
                timeout_ms: 10_000,
                transport: "utp",
            })
        );
        handle = receiver;
        await until(
            () => silent.received,
            (received) => received !== 0
        );
        unwrap(await api.connect_peer(receiver, address));
        await until(
            async () => unwrap(await api.snapshot(receiver)),
            (snapshot) => {
                assert.notEqual(
                    snapshot.state,
                    "failed",
                    snapshot.error?.message ?? "TransferFailed"
                );
                return snapshot.state === "complete";
            }
        );
        assert.deepEqual(await readFile(join(directory, "output")), value.data[0]);
        assert(source.child.stdin);
        source.child.stdin.end("stop\n");
        assert.equal(await bounded(source.closed, 3000), 0, source.errors);
        const line = source.errors.trimEnd().split("\n").at(-1);
        assert(line);
        const stats = JSON.parse(line) as {
            utp_only: boolean;
            incoming_utp: boolean;
            uploaded_bytes: number;
        };
        assert.equal(stats.utp_only, true);
        assert.equal(stats.incoming_utp, true);
        assert(stats.uploaded_bytes >= (value.data[0]?.length ?? Number.MAX_SAFE_INTEGER));
        console.log(`SDK live peer independent C++ libtorrent/uTP: ${line} passed`);
    } finally {
        clearTimeout(timer);
        if (handle !== undefined) {
            unwrap(await api.remove(handle));
        }
        await silent.close();
        await source.stop();
    }
}

const [, , runtime] = process.argv;
assert(runtime === "bun" || runtime === "node");
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const directory = await mkdtemp(join(tmpdir(), "zt-live-peers-"));
const api = await engine(runtime, addon);
try {
    for (const transport of ["tcp", "utp"] as const) {
        for (const format of ["v1", "v2", "hybrid"] as const) {
            for (const cached of [false, true]) {
                await scenario(api, directory, { cached, format, restart: false, transport });
            }
        }
        await scenario(api, directory, { cached: false, format: "v1", restart: true, transport });
    }
    const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
    if (reference) {
        await reference_scenario(api, directory, resolve(reference));
    }
} finally {
    unwrap(await api.close());
    await rm(directory, { force: true, recursive: true });
}
