import assert from "node:assert/strict";
import { createSocket } from "node:dgram";
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { Result } from "../src/result.ts";
import type { DownloadOptions, Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import {
    bind,
    bounded,
    type Content,
    content,
    Discovery,
    exact,
    listening,
    magnet,
    observe,
    Process,
    peer,
    port,
    Relay,
    rebind,
    remove_content,
    restore,
    seed,
    type Topic,
    until,
    v1_data,
    v1_hash,
} from "./utp_ipv6_fixture.ts";

const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const script = fileURLToPath(import.meta.url);
const ready_pattern = /^ready\n/u;
const reference_ready = /^listening: (?<address>\[::1\]:\d+)\n/u;

async function start(
    engine: Engine,
    value: Content,
    address: string,
    output_path: string,
    options: { direct?: boolean; resume?: boolean; auto?: boolean; topic?: Topic } = {}
): Promise<number> {
    const common = {
        output_path,
        resume_existing: options.resume,
        seed_after_download: options.auto ? { listen_address: "[::1]:0" } : undefined,
        transport: "utp" as const,
    };
    return unwrap(
        await (options.direct
            ? engine.start_v2({ ...common, peer_address: address, torrent: value.torrent })
            : engine.start({ ...common, magnet: magnet(value, address, options.topic) }))
    );
}

async function completed(
    engine: Engine,
    value: Content,
    handle: number,
    output: string
): Promise<void> {
    const snapshot = await observe(engine, handle, (state) => state.state === "complete");
    assert.equal(snapshot.verified_bytes, value.length_bytes);
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.info_hash, value.hash);
    assert.equal("meta_version" in metadata, value.v2);
    if (value.hash_v1) {
        assert("info_hash_v1" in metadata);
        assert.equal(metadata.info_hash_v1, value.hash_v1);
    }
    await exact(value, output);
}

async function repair(
    engine: Engine,
    value: Content,
    address: string,
    output: string
): Promise<void> {
    const path = value.v2 ? join(output, "a") : output;
    const bytes = await readFile(path);
    assert(bytes.length > 0 && bytes.length <= 65_536);
    bytes[0] = ((bytes[0] ?? 0) + 1) % 256;
    await writeFile(path, bytes);
    const handle = await start(engine, value, address, output, { direct: value.v2, resume: true });
    try {
        await completed(engine, value, handle, output);
        const snapshot = unwrap(await engine.snapshot(handle));
        assert(snapshot.written_bytes > 0n && snapshot.written_bytes < value.length_bytes);
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function routes(engine: Engine, value: Content): Promise<void> {
    const source = await seed(engine, value);
    try {
        const address = peer(await listening(engine, source));
        let choices: (Topic | "direct")[] = ["btih"];
        if (value.v2) {
            choices = value.hash_v1 ? ["direct", "btmh", "dual", "btih"] : ["direct", "btmh"];
        }
        for (const mode of choices) {
            const output = join(value.directory, `route-${mode}`);
            const handle = await start(
                engine,
                value,
                address,
                output,
                mode === "direct" ? { direct: true } : { topic: mode }
            );
            try {
                await completed(engine, value, handle, output);
                assert.equal(
                    unwrap(await engine.snapshot(handle)).written_bytes,
                    value.length_bytes
                );
                const bytes = unwrap(
                    await engine.read(handle, {
                        file_index: 0,
                        length_bytes: 257,
                        offset_bytes: 0n,
                    })
                );
                assert.deepEqual(Buffer.from(bytes), value.files[0]?.bytes.subarray(0, 257));
            } finally {
                unwrap(await engine.remove(handle));
            }
            if (mode === choices[0]) {
                await repair(engine, value, address, output);
            }
        }
        const sent = await observe(engine, source, (state) => state.active_connections === 0);
        assert(sent.connections_accepted > 0);
        assert(sent.uploaded_bytes >= value.length_bytes);
        assert.equal(sent.peer_errors, 0);
    } finally {
        unwrap(await engine.remove(source));
    }
}

async function no_ipv4(port_number: number): Promise<void> {
    const socket = createSocket("udp4");
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        const syn = Buffer.alloc(20);
        syn[0] = 0x41;
        syn.writeUInt16BE(1234, 2);
        syn.writeUInt32BE(65_536, 12);
        syn.writeUInt16BE(7, 16);
        await new Promise<void>((finished, reject) => {
            socket.once("error", reject);
            socket.once("message", () => reject(new Error("ImplicitDualStack")));
            timer = setTimeout(finished, 200);
            socket.send(syn, port_number, "127.0.0.1");
        });
    } finally {
        clearTimeout(timer);
        await new Promise<void>((closed) => socket.close(closed));
    }
}

async function wildcard_lifecycle(engine: Engine, value: Content): Promise<void> {
    const source = await seed(engine, value, true);
    try {
        const initial = await listening(engine, source);
        assert(initial.bound_address);
        await no_ipv4(port(initial.bound_address));
        assert.equal(unwrap(await engine.snapshot(source)).connections_accepted, 0);
        const output = join(value.directory, "wildcard-copy");
        const handle = await start(engine, value, peer(initial), output);
        try {
            await completed(engine, value, handle, output);
        } finally {
            unwrap(await engine.remove(handle));
        }
        const paused = unwrap(await engine.pause(source));
        assert.equal(paused.state, "paused");
        assert.equal(paused.listening, false);
        assert.equal(paused.active_connections, 0);
        await rebind(initial.bound_address);
        unwrap(await engine.resume(source));
        const resumed = await listening(engine, source);
        const copy = await start(
            engine,
            value,
            peer(resumed),
            join(value.directory, "resumed-copy")
        );
        try {
            await completed(engine, value, copy, join(value.directory, "resumed-copy"));
        } finally {
            unwrap(await engine.remove(copy));
        }
        assert(unwrap(await engine.snapshot(source)).uploaded_bytes >= value.length_bytes);
    } finally {
        unwrap(await engine.remove(source));
    }
    assert.equal((await engine.snapshot(source)).error?.code, "InvalidTransferHandle");
}

async function automatic(engine: Engine, value: Content): Promise<void> {
    let origin: number | undefined = await seed(engine, value);
    let receiver: number | undefined;
    const output = join(value.directory, "auto-source");
    try {
        receiver = await start(engine, value, peer(await listening(engine, origin)), output, {
            auto: true,
            topic: value.v2 && value.hash_v1 ? "dual" : undefined,
        });
        const initial = await listening(engine, receiver);
        assert.equal(initial.state, "complete");
        assert.equal(initial.mode, "seed");
        assert.equal(initial.written_bytes, value.length_bytes);
        await exact(value, output);
        unwrap(await engine.remove(origin));
        origin = undefined;
        await rm(value.source_path, { recursive: value.v2 });
        for (const iteration of [0, 1]) {
            if (iteration) {
                const paused: TransferSnapshot = unwrap(await engine.pause(receiver));
                assert.equal(paused.state, "paused");
                assert(initial.bound_address);
                await rebind(initial.bound_address);
                unwrap(await engine.resume(receiver));
            }
            const ready = await listening(engine, receiver);
            assert.equal(ready.state, "complete");
            assert.equal(ready.verified_bytes, initial.verified_bytes);
            assert.equal(ready.written_bytes, initial.written_bytes);
            const copy_path = join(value.directory, `auto-copy-${iteration}`);
            const copy = await start(engine, value, peer(ready), copy_path);
            try {
                await completed(engine, value, copy, copy_path);
            } finally {
                unwrap(await engine.remove(copy));
            }
            assert(unwrap(await engine.snapshot(receiver)).uploaded_bytes >= value.length_bytes);
        }
    } finally {
        if (origin !== undefined) {
            unwrap(await engine.remove(origin));
        }
        if (receiver !== undefined) {
            unwrap(await engine.remove(receiver));
        }
        await restore(value);
    }
}

async function discovery(engine: Engine, value: Content): Promise<void> {
    const source = await seed(engine, value);
    try {
        const address = peer(await listening(engine, source));
        for (const mode of ["tracker", "dht"] as const) {
            const network = new Discovery();
            try {
                await network.start(mode, value.hash, port(address));
                const output = join(value.directory, `discovered-${mode}`);
                const tracker = encodeURIComponent(`udp://[::1]:${network.port}/announce`);
                const handle = unwrap(
                    await engine.start({
                        dht_bootstrap: mode === "dht" ? `[::1]:${network.port}` : undefined,
                        magnet:
                            `magnet:?xt=urn:btih:${value.hash}` +
                            (mode === "tracker" ? `&tr=${tracker}` : ""),
                        output_path: output,
                        transport: "utp",
                    })
                );
                try {
                    await completed(engine, value, handle, output);
                    assert(network.queries > 0);
                    const snapshot = unwrap(await engine.snapshot(handle));
                    assert.equal(
                        mode === "tracker" ? snapshot.tracker.enabled : snapshot.dht.enabled,
                        true
                    );
                } finally {
                    unwrap(await engine.remove(handle));
                }
            } finally {
                await network.close();
            }
        }
    } finally {
        unwrap(await engine.remove(source));
    }
}

async function fallback(engine: Engine, value: Content): Promise<void> {
    const silent = createSocket({ ipv6Only: true, type: "udp6" });
    const silent_port = await bind(silent);
    let packets = 0;
    let syn_seen = false;
    let failure: unknown;
    silent.on("error", (error) => {
        failure = error;
    });
    silent.on("message", (bytes) => {
        packets += 1;
        if (packets > 32 || bytes.length !== 20 || (bytes[0] !== 0x41 && bytes[0] !== 0x31)) {
            failure = new Error("UnexpectedSilentPeerPacket");
        }
        if (bytes[0] === 0x41) {
            syn_seen = true;
        }
    });
    let source: number | undefined;
    try {
        source = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path: value.source_path,
                torrent: value.torrent,
                transport: "utp",
            })
        );
        const ready = await listening(engine, source);
        const address = ready.bound_address;
        assert(typeof address === "string" && address.startsWith("127.0.0.1:"));
        const first = encodeURIComponent(`[::1]:${silent_port}`);
        const second = encodeURIComponent(address);
        const output_path = join(value.directory, "family-fallback");
        const receiver = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btih:${value.hash}&x.pe=${first}&x.pe=${second}`,
                output_path,
                peer_timeout_ms: 300,
                transport: "utp",
            })
        );
        try {
            await completed(engine, value, receiver, output_path);
            assert(syn_seen);
            assert.equal(failure, undefined);
        } finally {
            unwrap(await engine.remove(receiver));
        }
    } finally {
        try {
            if (source !== undefined) {
                unwrap(await engine.remove(source));
            }
        } finally {
            await new Promise<void>((closed) => silent.close(closed));
        }
    }
}

async function child_client(engine: Engine, uri: string): Promise<void> {
    const output = process.argv.find((arg) => arg.startsWith("--output="))?.slice(9);
    assert(output);
    process.stdout.write("ready\n");
    const go = await bounded(
        new Promise<Buffer>((received, reject) => {
            process.stdin.once("data", received);
            process.stdin.once("error", reject);
            process.stdin.once("end", () => reject(new Error("MissingStartGate")));
        })
    );
    assert.equal(go.toString(), "go\n");
    const handle = unwrap(
        await engine.start({ magnet: uri, output_path: output, transport: "utp" })
    );
    const completed = await observe(engine, handle, (state) => state.state === "complete");
    assert.equal(completed.verified_bytes, 40_001n);
    assert.equal(unwrap(await engine.metadata(handle)).info_hash, v1_hash);
    assert.deepEqual(await readFile(output), v1_data);
    unwrap(await engine.remove(handle));
    process.stdout.write("done\n");
}

async function concurrent(engine: Engine, value: Content, runtime: string): Promise<void> {
    const source = await seed(engine, value);
    const initial = await listening(engine, source);
    const source_port = port(peer(initial));
    const relays = [new Relay(), new Relay()];
    const children: Process[] = [];
    try {
        for (const [index, relay] of relays.entries()) {
            await relay.start(source_port);
            const uri = magnet(value, `[::1]:${relay.port}`);
            children.push(
                new Process(process.execPath, [
                    script,
                    runtime,
                    `--client=${uri}`,
                    `--output=${join(value.directory, `parallel-${index}`)}`,
                    `--addon=${addon}`,
                ])
            );
        }
        await until(() => children.every((child) => ready_pattern.test(child.output)), Boolean);
        for (const child of children) {
            child.child.stdin?.end("go\n");
        }
        await observe(
            engine,
            source,
            (state) => state.active_connections === 2 && relays.every((relay) => relay.blocked)
        );
        for (const relay of relays) {
            await relay.poison(source_port);
            relay.release();
        }
        for (const child of children) {
            assert.equal(await bounded(child.closed, 8000), 0, child.errors);
            assert.equal(child.output, "ready\ndone\n");
        }
        const sent = await observe(engine, source, (state) => state.active_connections === 0);
        assert(sent.uploaded_bytes >= 80_002n);
        assert(sent.connections_accepted >= 4);
        assert.equal(sent.peer_errors, 0);
    } finally {
        await Promise.all(children.map((child) => child.stop()));
        await Promise.all(relays.filter((relay) => relay.port > 0).map((relay) => relay.close()));
        unwrap(await engine.remove(source));
    }
}

async function reject(engine: Engine, result: Result<number>, expected: string): Promise<void> {
    if (result.error) {
        assert.equal(result.error.code, expected);
        return;
    }
    try {
        const failed = await until(
            () => engine.snapshot(result.data).then(unwrap),
            (state) => state.state === "failed"
        );
        assert.equal(failed.error?.code, expected);
    } finally {
        unwrap(await engine.remove(result.data));
    }
}

async function invalid(engine: Engine, value: Content, v2: Content): Promise<void> {
    const output_path = join(value.directory, "rejected");
    for (const [address, code] of [
        ["[fe80::1]:1", "ScopedAddressUnsupported"],
        ["[::ffff:127.0.0.1]:1", "UnsupportedPeerAddress"],
        ["[::]:1", "UnsupportedPeerAddress"],
        ["[ff02::1]:1", "UnsupportedPeerAddress"],
    ]) {
        assert(address && code);
        await reject(
            engine,
            await engine.start_v2({
                output_path,
                peer_address: address,
                torrent: v2.torrent,
                transport: "utp",
            }),
            code
        );
        await reject(
            engine,
            await engine.start({ magnet: magnet(value, address), output_path, transport: "utp" }),
            code
        );
        await assert.rejects(readFile(output_path), { code: "ENOENT" });
    }
    for (const [address, code] of [
        ["[fe80::1]:0", "ScopedAddressUnsupported"],
        ["[::ffff:127.0.0.1]:0", "InvalidListenAddress"],
        ["[ff02::1]:0", "InvalidListenAddress"],
    ]) {
        assert(address && code);
        await reject(
            engine,
            await engine.start_seed({
                listen_address: address,
                source_path: value.source_path,
                torrent: value.torrent,
                transport: "utp",
            }),
            code
        );
        const options: DownloadOptions = {
            magnet: magnet(value, "[::1]:1"),
            output_path,
            seed_after_download: { listen_address: address },
            transport: "utp",
        };
        await reject(engine, await engine.start(options), code);
        await assert.rejects(readFile(output_path), { code: "ENOENT" });
    }
}

async function engine(runtime: string): Promise<Engine> {
    const binding = await import(runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js");
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    return unwrap(await create(addon));
}

function record(text: string): Record<string, unknown> {
    const line = text
        .trimEnd()
        .split("\n")
        .filter((value) => value.startsWith("{"))
        .at(-1);
    assert(line, `MissingReferenceStats:${text}`);
    const result: unknown = JSON.parse(line);
    assert(typeof result === "object" && result !== null && !Array.isArray(result));
    return result as Record<string, unknown>;
}

async function reference_files(value: Content): Promise<{ torrent: string; parent: string }> {
    const parent = join(value.directory, "reference-source");
    const directory = value.v2 ? join(parent, value.name) : parent;
    await mkdir(value.v2 ? join(directory, "nested") : directory, { recursive: true });
    for (const file of value.files) {
        await writeFile(join(directory, value.v2 ? file.name : value.name), file.bytes);
    }
    const torrent = join(value.directory, "reference.torrent");
    await writeFile(torrent, value.torrent);
    return { parent, torrent };
}

async function reference_address(child: Process): Promise<string> {
    return await until(
        () => {
            assert.equal(child.child.exitCode, null, child.errors);
            assert.equal(child.child.signalCode, null, child.errors);
            return reference_ready.exec(child.output)?.groups?.address;
        },
        (address) => address !== undefined
    ).then((address) => {
        assert(address);
        return address;
    });
}

async function from_reference(api: Engine, value: Content, binary: string): Promise<void> {
    const paths = await reference_files(value);
    const child = new Process(binary, ["seed6", paths.torrent, paths.parent]);
    let receiver: number | undefined;
    child.child.stdin?.on("error", () => undefined);
    try {
        const address = await reference_address(child);
        const output = join(value.directory, "from-reference");
        receiver = await start(api, value, address, output, {
            topic: value.hash_v1 ? "dual" : undefined,
        });
        await completed(api, value, receiver, output);
        unwrap(await api.remove(receiver));
        receiver = undefined;
        assert(child.child.stdin);
        child.child.stdin.end("stop\n");
        assert.equal(await bounded(child.closed, 4000), 0, child.errors);
        const stats = record(child.errors);
        assert.equal(stats.version, "2.1.2.0");
        assert.equal(stats.utp_only, true);
        assert.equal(stats.ipv6, true);
        assert.equal(stats.incoming_utp, true);
        assert(typeof stats.uploaded_bytes === "number");
        assert(Number.isSafeInteger(stats.uploaded_bytes));
        assert(BigInt(stats.uploaded_bytes) >= value.length_bytes);
        process.stdout.write(`IPv6 reference seed ${JSON.stringify(stats)}\n`);
    } finally {
        try {
            if (receiver !== undefined) {
                unwrap(await api.remove(receiver));
            }
        } finally {
            await child.stop();
        }
    }
}

async function to_reference(api: Engine, value: Content, binary: string): Promise<void> {
    const paths = await reference_files(value);
    const destination = join(value.directory, "reference-download");
    await mkdir(destination);
    const source = await seed(api, value);
    const ready = await listening(api, source);
    const child = new Process(binary, ["download6", paths.torrent, destination, peer(ready)]);
    try {
        assert.equal(await bounded(child.closed, 25_000), 0, child.errors);
        const stats = record(child.output);
        assert.equal(stats.utp_only, true);
        assert.equal(stats.ipv6, true);
        assert.equal(stats.utp_drained, true);
        assert(typeof stats.downloaded_bytes === "number");
        assert(Number.isSafeInteger(stats.downloaded_bytes));
        const ceiling = value.files.reduce(
            (sum, file) => sum + BigInt(Math.ceil(file.bytes.length / 32_768) * 32_768),
            0n
        );
        assert(BigInt(stats.downloaded_bytes) >= value.length_bytes);
        assert(BigInt(stats.downloaded_bytes) <= ceiling);
        await exact(value, join(destination, value.name));
        const sent = await observe(api, source, (state) => state.active_connections === 0);
        assert.equal(sent.state, "running");
        assert.equal(sent.connections_accepted, 1);
        assert.equal(sent.peer_errors, 0);
        assert(sent.uploaded_bytes >= BigInt(stats.downloaded_bytes));
        process.stdout.write(`IPv6 reference download ${JSON.stringify(stats)}\n`);
    } finally {
        try {
            await child.stop();
        } finally {
            unwrap(await api.remove(source));
        }
    }
    assert(ready.bound_address);
    await rebind(ready.bound_address);
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const uri = process.argv.find((arg) => arg.startsWith("--client="))?.slice(9);
    if (uri) {
        const client = await engine(runtime);
        try {
            await child_client(client, uri);
        } finally {
            unwrap(await client.close());
        }
        return;
    }
    const values: Content[] = [];
    let api: Engine | undefined;
    try {
        values.push(await content(false));
        values.push(await content(true));
        values.push(await content(true, true));
        api = await engine(runtime);
        const [v1, v2] = values;
        assert(v1 && v2);
        await invalid(api, v1, v2);
        await concurrent(api, v1, runtime);
        await wildcard_lifecycle(api, v1);
        await fallback(api, v1);
        for (const value of values) {
            await routes(api, value);
            await automatic(api, value);
        }
        await discovery(api, v1);
        const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
        if (reference) {
            for (const value of values) {
                await from_reference(api, value, resolve(reference));
                await to_reference(api, value, resolve(reference));
            }
        } else {
            process.stdout.write(`SDK IPv6 reference ${runtime}: skipped (no --reference)\n`);
        }
        unwrap(await api.close());
        assert.equal((await api.snapshot(1)).error?.code, "EngineClosed");
        process.stdout.write(`SDK IPv6 uTP ${runtime}: passed\n`);
    } finally {
        if (api) {
            unwrap(await api.close());
        }
        await Promise.all(values.map(remove_content));
    }
}

await main();
